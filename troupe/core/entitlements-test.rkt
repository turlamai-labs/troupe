#lang racket/base

;; Workspace entitlements: the internal default plan migrates in on first
;; load, seat and node limits refuse invites and new nodes past the limit,
;; and an expired workspace is read-only: writes answer 403
;; workspace-expired while sign-in, history and the agent list still work.
;; Extending the plan restores writes at once. The codes registry covers
;; minting, binding, status and revocation. The clock is entitlement-now,
;; so expiry is tested without sleeping.

(require json
         rackunit
         racket/file
         racket/list
         racket/port
         racket/string
         racket/tcp
         "accounts.rkt"
         "entitlements.rkt"
         "../../server.rkt")

(define port 8873)
(define root (make-temporary-file "troupe-entitlements-test~a" 'directory))
(define now (+ (current-seconds) 3600))

(define-values (url shutdown)
  (parameterize ([troupe-root root] [entitlement-now now])
    (troupe-serve! #:port port)))
(troupe-root root)
(entitlement-now now)
(define glaze-token (cadr (regexp-match #px"glaze-token=([a-z0-9]+)" url)))

;; A JSON POST. `session` is the troupe_session cookie to send, if any.
;; Answers with the HTTP status, the parsed body and the session token.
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

;; ---------- migration: the default workspace picks up the internal plan ---

(define-values (claim-s claim-body admin-session)
  (post "/api/account/claim" (hasheq 'name "吉人" 'password "owner-pass-123")))
(check-equal? claim-s 200 (format "~s" claim-body))

(define-values (ws-s ws-body ws-ign) (post "/api/workspaces" (hasheq) admin-session))
(check-equal? ws-s 200)
(define default-ws (first (hash-ref ws-body 'workspaces)))
(define default-plan (hash-ref default-ws 'plan))
(check-equal? (hash-ref default-plan 'name) "内部")
(check-equal? (hash-ref default-plan 'seats) 0)
(check-equal? (hash-ref default-plan 'nodes) 0)
(check-false (hash-ref default-plan 'expiresAt #f))
(check-false (hash-ref default-plan 'expired))

;; ensure-plans! is idempotent and leaves the plan in place.
(ensure-plans!)
(define ws-after (find-workspace default-workspace-id))
(check-equal? (hash-ref (workspace-plan ws-after) 'name) "内部")

;; ---------- seat limit -------------------------------------------------------

(void (workspace-set-plan! default-workspace-id
                           (hasheq 'name "团队" 'seats 2 'nodes 0 'expiresAt #f)))

(define-values (alice-s alice-body alice-ign)
  (post "/api/accounts/create" (hasheq 'name "Alice" 'password "alice-pass-123") admin-session))
(check-equal? alice-s 200 (format "~s" alice-body))

;; The owner and Alice fill the two seats; a third invite is refused.
(define-values (bob-s bob-body bob-ign)
  (post "/api/accounts/create" (hasheq 'name "Bob" 'password "bob-pass-123") admin-session))
(check-equal? bob-s 403)
(check-equal? (hash-ref bob-body 'code "") "seat-limit")

;; Unlimited seats (0) refuse nobody: restore the internal plan.
(void (workspace-set-plan! default-workspace-id
                           (hasheq 'name "内部" 'seats 0 'nodes 1 'expiresAt #f)))
(define-values (carol-s carol-body carol-ign)
  (post "/api/accounts/create" (hasheq 'name "Carol" 'password "carol-pass-123") admin-session))
(check-equal? carol-s 200 (format "~s" carol-body))

;; ---------- node limit -------------------------------------------------------

;; A node session, the way a desktop client signs in.
(define-values (node-login-s node-login-body node-session)
  (post "/api/account/login" (hasheq 'name "吉人" 'password "owner-pass-123")
        #f "troupe-node/Windows"))
(check-equal? node-login-s 200)

(define engines (list (hasheq 'id "claude-code" 'name "Claude Code" 'installed #t)))
(define-values (n1-s n1-body n1-ign)
  (post "/api/node/register" (hasheq 'name "Desktop-1" 'platform "windows" 'engines engines)
        node-session))
(check-equal? n1-s 200 (format "~s" n1-body))
(define node-id (hash-ref n1-body 'nodeId))

;; A second device signs in with its own session and hits the one-node limit.
(define-values (node2-login-s node2-login-body node2-session)
  (post "/api/account/login" (hasheq 'name "吉人" 'password "owner-pass-123")
        #f "troupe-node/macos"))
(check-equal? node2-login-s 200)
(define-values (n2-s n2-body n2-ign)
  (post "/api/node/register" (hasheq 'name "Desktop-2" 'platform "windows" 'engines engines)
        node2-session))
(check-equal? n2-s 403)
(check-equal? (hash-ref n2-body 'code "") "node-limit")

;; Re-registering the existing node reuses its record and is not counted.
(define-values (n1b-s n1b-body n1b-ign)
  (post "/api/node/register" (hasheq 'name "Desktop-1" 'platform "windows" 'engines engines)
        node-session))
(check-equal? n1b-s 200)
(check-equal? (hash-ref n1b-body 'nodeId) node-id)

;; ---------- expiry: read-only ------------------------------------------------

(void (workspace-set-plan! default-workspace-id
                           (hasheq 'name "团队" 'seats 0 'nodes 0
                                   'expiresAt (- now 60))))

;; Sign-in and the read surfaces still work.
(define-values (login-s login-body login-ign)
  (post "/api/account/login" (hasheq 'name "Alice" 'password "alice-pass-123")))
(check-equal? login-s 200)
(define-values (agents-s agents-body agents-ign) (post "/api/agents" (hasheq) admin-session))
(check-equal? agents-s 200)
(define-values (me-s me-body me-ign) (post "/api/account/me" (hasheq) admin-session))
(check-equal? me-s 200)
(check-true (hash-ref (hash-ref me-body 'workspacePlan) 'expired))

;; Writes are refused with workspace-expired.
(define-values (chat-s chat-body chat-ign)
  (post "/api/chat" (hasheq 'agent "assistant" 'conversation "c1" 'text "hi") admin-session))
(check-equal? chat-s 403)
(check-equal? (hash-ref chat-body 'code "") "workspace-expired")

(define-values (agent-s agent-body agent-ign)
  (post "/api/agents/create" (hasheq 'fields (hasheq 'name "Dup" 'engine "doubao")) admin-session))
(check-equal? agent-s 403)
(check-equal? (hash-ref agent-body 'code "") "workspace-expired")

(define-values (skill-s skill-body skill-ign)
  (post "/api/skills" (hasheq 'name "draft" 'markdown "# Draft") admin-session))
(check-equal? skill-s 403)
(check-equal? (hash-ref skill-body 'code "") "workspace-expired")

(define-values (settings-s settings-body settings-ign)
  (post "/api/settings/save" (hasheq 'key "notify.device" 'value #f) admin-session))
(check-equal? settings-s 403)
(check-equal? (hash-ref settings-body 'code "") "workspace-expired")

;; Extending the plan restores writes at once, no restart.
(void (workspace-set-plan! default-workspace-id
                           (hasheq 'name "团队" 'seats 0 'nodes 0
                                   'expiresAt (+ now (* 30 86400)))))
(define-values (me2-s me2-body me2-ign) (post "/api/account/me" (hasheq) admin-session))
(check-equal? me2-s 200)
(check-false (hash-ref (hash-ref me2-body 'workspacePlan) 'expired))

;; ---------- codes registry ----------------------------------------------------

(define code-rec
  (code-create! (hasheq 'name "团队" 'seats 3 'nodes 2 'expiresAt (+ now (* 30 86400))) "beta"))
(define code (hash-ref code-rec 'code))
(check-equal? (code-status code-rec) "unused")
(check-true (code-usable? code))

(define bound (code-bind! code "alice" "default"))
(check-not-false bound)
(check-equal? (code-status bound) "used")
(check-false (code-usable? code))
(check-equal? (hash-ref bound 'usedBy) "alice")
(check-equal? (hash-ref bound 'workspace) "default")

(define revoked-rec (code-create! (hasheq 'name "团队" 'seats 1 'nodes 1 'expiresAt #f) ""))
(check-true (code-revoke! (hash-ref revoked-rec 'code)))
(check-equal? (code-status (code-record (hash-ref revoked-rec 'code))) "revoked")
(check-false (code-usable? (hash-ref revoked-rec 'code)))

(define listed (map code-value (codes-list)))
(check-equal? (length listed) 2)
(define listed-code (for/or ([c (in-list listed)] #:when (string=? (hash-ref c 'code "") code)) c))
(check-equal? (hash-ref listed-code 'status) "used")
(check-equal? (hash-ref (hash-ref listed-code 'plan) 'seats) 3)

(shutdown)
(delete-directory/files root)
