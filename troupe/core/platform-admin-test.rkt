#lang racket/base

;; Platform admin routes: mint codes (single and batch), list, revoke, and
;; adjust a workspace's plan. Gated by the account-level platformAdmin flag;
;; a plain member and a session-less request are refused.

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
         "../../server.rkt")

(define port 8875)
(define root (make-temporary-file "troupe-platform-test~a" 'directory))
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

;; ---------- bootstrap: the owner is the platform admin ----------

(define-values (claim-s claim-body owner-session)
  (post "/api/account/claim" (hasheq 'name "吉人" 'password "owner-pass-123")))
(check-equal? claim-s 200 (format "~s" claim-body))
(check-true (account-platform-admin? default-account))

;; Session-less request is refused before the admin check.
(define-values (anon-s anon-body anon-ign) (post "/api/platform/codes/list" (hasheq)))
(check-equal? anon-s 401)
(check-equal? (hash-ref anon-body 'code "") "account-required")

;; ---------- single code ----------

(define-values (create-s create-body create-ign)
  (post "/api/platform/codes"
        (hasheq 'name "团队" 'seats 5 'nodes 2 'days 30 'note "销售试用")
        owner-session))
(check-equal? create-s 200 (format "~s" create-body))
(define code-row (hash-ref create-body 'code))
(check-equal? (hash-ref code-row 'status) "unused")
(check-equal? (hash-ref code-row 'note) "销售试用")
(define created-plan (hash-ref code-row 'plan))
(check-equal? (hash-ref created-plan 'seats) 5)
(check-equal? (hash-ref created-plan 'nodes) 2)
(check-not-false (hash-ref created-plan 'expiresAt #f))
(define first-code (hash-ref code-row 'code))

;; A code that never expires carries a false deadline.
(define-values (open-s open-body open-ign)
  (post "/api/platform/codes" (hasheq 'name "内部" 'seats 0 'nodes 0) owner-session))
(check-equal? open-s 200)
(check-false (hash-ref (hash-ref (hash-ref open-body 'code) 'plan) 'expiresAt #f))

;; ---------- batch ----------

(define-values (batch-s batch-body batch-ign)
  (post "/api/platform/codes/batch"
        (hasheq 'count 3 'name "团队" 'seats 3 'nodes 1 'days 14)
        owner-session))
(check-equal? batch-s 200)
(check-equal? (length (hash-ref batch-body 'codes)) 3)

(define-values (zero-s zero-body zero-ign)
  (post "/api/platform/codes/batch" (hasheq 'count 0) owner-session))
(check-equal? zero-s 400)
(check-equal? (hash-ref zero-body 'code "") "invalid-count")

(define-values (many-s many-body many-ign)
  (post "/api/platform/codes/batch" (hasheq 'count 51) owner-session))
(check-equal? many-s 400)
(check-equal? (hash-ref many-body 'code "") "invalid-count")

;; ---------- list ----------

(define-values (list-s list-body list-ign) (post "/api/platform/codes/list" (hasheq) owner-session))
(check-equal? list-s 200)
(define listed (hash-ref list-body 'codes))
;; Newest first: the batch lands ahead of the single codes.
(check-equal? (length listed) 5)
(check-equal? (hash-ref (first listed) 'status) "unused")

;; ---------- revoke ----------

(define-values (missing-s missing-body missing-ign)
  (post "/api/platform/codes/revoke" (hasheq 'code "TRP-XXXXX-XXXXX") owner-session))
(check-equal? missing-s 404)
(check-equal? (hash-ref missing-body 'code "") "not-found")

(define-values (rev-s rev-body rev-ign)
  (post "/api/platform/codes/revoke" (hasheq 'code first-code) owner-session))
(check-equal? rev-s 200)
(check-equal? (hash-ref (hash-ref rev-body 'code) 'status) "revoked")

(define-values (_list-s2 list-body2 _) (post "/api/platform/codes/list" (hasheq) owner-session))
(define listed-2 (hash-ref list-body2 'codes))
(check-equal? (hash-ref (for/or ([c (in-list listed-2)]
                                 #:when (string=? (hash-ref c 'code) first-code)) c)
                        'status)
              "revoked")

;; ---------- workspaces and plan adjust ----------

(define-values (ws-s ws-body ws-ign) (post "/api/platform/workspaces" (hasheq) owner-session))
(check-equal? ws-s 200)
(define ws-rows (hash-ref ws-body 'workspaces))
(check-equal? (length ws-rows) 1)
(define default-row (first ws-rows))
(define default-ws-id (hash-ref default-row 'id))
(check-equal? (hash-ref default-row 'ownerName) "吉人")
(define default-plan (hash-ref default-row 'plan))
;; The legacy default workspace starts on the internal unlimited plan.
(check-equal? (hash-ref default-plan 'seats) 0)
(check-equal? (hash-ref default-plan 'nodes) 0)

(define-values (adj-s adj-body adj-ign)
  (post "/api/platform/workspaces/plan"
        (hasheq 'id default-ws-id 'name "团队" 'seats 8 'nodes 3 'extendDays 30)
        owner-session))
(check-equal? adj-s 200 (format "~s" adj-body))
(define adj-plan (hash-ref (hash-ref adj-body 'workspace) 'plan))
(check-equal? (hash-ref adj-plan 'seats) 8)
(check-equal? (hash-ref adj-plan 'nodes) 3)
(check-not-false (hash-ref adj-plan 'expiresAt #f))

(define-values (no-ws-s no-ws-body no-ws-ign)
  (post "/api/platform/workspaces/plan" (hasheq 'id "nope" 'seats 1) owner-session))
(check-equal? no-ws-s 404)
(check-equal? (hash-ref no-ws-body 'code "") "not-found")

;; ---------- a plain member cannot reach the admin routes ----------

;; Open registration so the member needs no code.
(post "/api/platform/registration-mode" (hasheq 'mode "open") owner-session)
(define-values (reg-s reg-body member-session)
  (post "/api/account/register" (hasheq 'name "Member" 'password "member-pass-123")))
(check-equal? reg-s 200)

(define-values (denied-s denied-body denied-ign)
  (post "/api/platform/codes/list" (hasheq) member-session))
(check-equal? denied-s 403)
(check-equal? (hash-ref denied-body 'code "") "forbidden")

(define-values (denied2-s denied2-body denied2-ign)
  (post "/api/platform/workspaces" (hasheq) member-session))
(check-equal? denied2-s 403)

(shutdown)
(delete-directory/files root)
