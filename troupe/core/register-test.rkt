#lang racket/base

;; Registration with activation codes, the registration mode, and the
;; platform-admin flag. In code mode a signup needs an existing, unused,
;; unrevoked code; the code binds its plan to the account's own workspace.
;; In open mode signup needs no code and starts on the internal plan. Only
;; a platform admin can switch the mode. The default account is flagged
;; platform admin by the startup migration.

(require json
         rackunit
         racket/file
         racket/list
         racket/port
         racket/string
         racket/tcp
         "account-id.rkt"
         "accounts.rkt"
         "entitlements.rkt"
         "platform.rkt"
         "../../server.rkt")

(define port 8874)
(define root (make-temporary-file "troupe-register-test~a" 'directory))
(define now (current-seconds))

(define-values (url shutdown)
  (parameterize ([troupe-root root])
    (troupe-serve! #:port port)))
(troupe-root root)
(define glaze-token (cadr (regexp-match #px"glaze-token=([a-z0-9]+)" url)))

(define (post path body [session #f] [ua "Mozilla/5.0 (iPhone) Safari/605"])
  (define payload (string->bytes/utf-8 (jsexpr->string body)))
  (define-values (in out) (tcp-connect "127.0.0.1" port))
  (define cookie (string-append "glaze_token=" glaze-token
                                (if session (string-append "; troupe_session=" session) "")))
  (write-bytes (string->bytes/utf-8
                (format "POST ~a HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\nUser-Agent: ~a\r\nContent-Type: application/json; charset=utf-8\r\nCookie: ~a\r\nContent-Length: ~a\r\n\r\n"
                        path ua cookie (bytes-length payload)))
               out)
  (write-bytes payload out)
  (close-output-port out)
  (define text (port->string in))
  (close-input-port in)
  (define status (string->number (cadr (regexp-match #px"HTTP/1\\.1 (\\d+)" text))))
  (define j (with-handlers ([exn:fail? (lambda (_) #f)])
              (string->jsexpr (cadr (regexp-match #px"\r\n\r\n(.*)$" text)))))
  (define m (regexp-match #px"troupe_session=([a-f0-9]+)" text))
  (values status j (and m (cadr m))))

;; ---------- bootstrap: the default account is the platform admin ----------

(define-values (claim-s claim-body owner-session)
  (post "/api/account/claim" (hasheq 'name "吉人" 'password "owner-pass-123")))
(check-equal? claim-s 200 (format "~s" claim-body))
(check-true (account-platform-admin? default-account))

(define-values (me-s me-body me-ign) (post "/api/account/me" (hasheq) owner-session))
(check-equal? me-s 200)
(check-equal? (hash-ref me-body 'registration) "code")
(check-true (hash-ref (hash-ref me-body 'account) 'platformAdmin #f))

;; ---------- code mode: code checks ------------------------------------------

(define-values (missing-s missing-body missing-ign)
  (post "/api/account/register" (hasheq 'name "Newbie" 'password "newbie-pass-123" 'code "")))
(check-equal? missing-s 400)
(check-equal? (hash-ref missing-body 'code "") "code-required")

(define-values (unknown-s unknown-body unknown-ign)
  (post "/api/account/register" (hasheq 'name "Newbie" 'password "newbie-pass-123"
                                       'code "TRP-AAAAA-BBBBB")))
(check-equal? unknown-s 400)
(check-equal? (hash-ref unknown-body 'code "") "invalid-code")

(define plan-expiry (+ now (* 30 86400)))
(define c1 (code-create! (hasheq 'name "团队" 'seats 3 'nodes 2 'expiresAt plan-expiry) "trial"))
(define code1 (hash-ref c1 'code))

(define-values (reg-s reg-body newbie-session)
  (post "/api/account/register" (hasheq 'name "Newbie" 'password "newbie-pass-123" 'code code1)))
(check-equal? reg-s 200 (format "~s" reg-body))
(define newbie-id (hash-ref (hash-ref reg-body 'account) 'id))
(define newbie-ws (hash-ref reg-body 'workspace))
(define newbie-ws-id (hash-ref newbie-ws 'id))
(define newbie-plan (hash-ref newbie-ws 'plan))
(check-equal? (hash-ref newbie-plan 'seats) 3)
(check-equal? (hash-ref newbie-plan 'nodes) 2)
(check-equal? (hash-ref newbie-plan 'name) "团队")
(check-equal? (hash-ref newbie-plan 'code) code1)

;; The code is bound to the new account and workspace.
(define bound (code-record code1))
(check-equal? (hash-ref bound 'usedBy) newbie-id)
(check-equal? (hash-ref bound 'workspace) newbie-ws-id)
(check-not-false (hash-ref bound 'usedAt #f))
(check-equal? (code-status bound) "used")

;; The same code cannot redeem again.
(define-values (used-s used-body used-ign)
  (post "/api/account/register" (hasheq 'name "Again" 'password "again-pass-123" 'code code1)))
(check-equal? used-s 403)
(check-equal? (hash-ref used-body 'code "") "code-used")

;; A revoked code is refused even before use.
(define c2 (code-create! (hasheq 'name "团队" 'seats 1 'nodes 1 'expiresAt #f) ""))
(check-true (code-revoke! (hash-ref c2 'code)))
(define-values (rev-s rev-body rev-ign)
  (post "/api/account/register" (hasheq 'name "Rev" 'password "rev-pass-123"
                                       'code (hash-ref c2 'code))))
(check-equal? rev-s 403)
(check-equal? (hash-ref rev-body 'code "") "code-revoked")

;; The invited member is not a platform admin and cannot switch the mode.
(define-values (denied-s denied-body denied-ign)
  (post "/api/platform/registration-mode" (hasheq 'mode "open") newbie-session))
(check-equal? denied-s 403)
(check-equal? (hash-ref denied-body 'code "") "forbidden")

;; ---------- open mode --------------------------------------------------------

(define-values (switch-s switch-body switch-ign)
  (post "/api/platform/registration-mode" (hasheq 'mode "open") owner-session))
(check-equal? switch-s 200)
(check-equal? (hash-ref switch-body 'registration) "open")

(define-values (open-s open-body open-session)
  (post "/api/account/register" (hasheq 'name "Opened" 'password "opened-pass-123")))
(check-equal? open-s 200 (format "~s" open-body))
(define open-ws (hash-ref open-body 'workspace))
(define open-plan (hash-ref open-ws 'plan))
(check-equal? (hash-ref open-plan 'name) "内部")
(check-equal? (hash-ref open-plan 'seats) 0)
(check-equal? (hash-ref open-plan 'nodes) 0)
(check-false (hash-ref open-plan 'expiresAt #f))

(define-values (me2-s me2-body me2-ign) (post "/api/account/me" (hasheq) owner-session))
(check-equal? (hash-ref me2-body 'registration) "open")

(shutdown)
(delete-directory/files root)
