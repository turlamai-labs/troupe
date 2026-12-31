#lang racket/base

;; End-to-end entitlement flow through the HTTP routes: a platform admin
;; mints a code, a newcomer registers with it and gets a plan-bound
;; workspace, the owner invites members up to the seat limit and the next
;; invite is refused, the workspace is expired and goes read-only, then an
;; extension restores writes at once. The clock is entitlement-now, so the
;; expiry step needs no sleeping.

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

(define port 8876)
(define root (make-temporary-file "troupe-fullflow-test~a" 'directory))
(define now (+ (current-seconds) 3600))

(define-values (url shutdown)
  (parameterize ([troupe-root root] [entitlement-now now])
    (troupe-serve! #:port port)))
(troupe-root root)
(entitlement-now now)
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

;; ---------- 1. claim the platform admin -------------------------------------

(define-values (claim-s claim-body admin-session)
  (post "/api/account/claim" (hasheq 'name "吉人" 'password "owner-pass-123")))
(check-equal? claim-s 200 (format "~s" claim-body))
(define-values (me-s me-body me-ign) (post "/api/account/me" (hasheq) admin-session))
(check-equal? me-s 200)
(check-true (hash-ref (hash-ref me-body 'account) 'platformAdmin #f))

;; ---------- 2. mint a code, register with it ---------------------------------

(define-values (code-s code-body code-ign)
  (post "/api/platform/codes"
        (hasheq 'name "团队" 'seats 2 'nodes 0 'days 30 'note "全流程")
        admin-session))
(check-equal? code-s 200 (format "~s" code-body))
(define invite-code (hash-ref (hash-ref code-body 'code) 'code))

(define-values (reg-s reg-body reg-session)
  (post "/api/account/register"
        (hasheq 'code invite-code 'name "小林" 'password "member-pass-123")))
(check-equal? reg-s 200 (format "~s" reg-body))
(define reg-account (hash-ref reg-body 'account))
(define reg-workspace (hash-ref reg-body 'workspace))
(check-equal? (hash-ref reg-account 'name) "小林")
(define reg-plan (hash-ref reg-workspace 'plan))
(check-equal? (hash-ref reg-plan 'seats) 2)
(check-equal? (hash-ref reg-plan 'name) "团队")

;; The code is now bound to the newcomer's account and workspace.
(define-values (list-s list-body list-ign) (post "/api/platform/codes/list" (hasheq) admin-session))
(check-equal? list-s 200)
(define bound
  (for/or ([c (in-list (hash-ref list-body 'codes))])
    (if (string=? (hash-ref c 'code "") invite-code) c #f)))
(check-not-false bound)
(check-equal? (hash-ref bound 'status) "used")
(check-equal? (hash-ref bound 'usedBy) (hash-ref reg-account 'id))

;; ---------- 3. seat limit on the default workspace ---------------------------

(define-values (ws-s ws-body ws-ign) (post "/api/workspaces" (hasheq) admin-session))
(check-equal? ws-s 200)
(define default-ws (first (hash-ref ws-body 'workspaces)))
(define default-id (hash-ref default-ws 'id))

(define-values (adj-s adj-body adj-ign)
  (post "/api/platform/workspaces/plan"
        (hasheq 'id default-id 'name "团队" 'seats 2 'nodes 0 'extendDays 30)
        admin-session))
(check-equal? adj-s 200 (format "~s" adj-body))

;; Owner is seat one; Alice fills seat two.
(define-values (alice-s alice-body alice-ign)
  (post "/api/accounts/create" (hasheq 'name "Alice" 'password "alice-pass-123") admin-session))
(check-equal? alice-s 200 (format "~s" alice-body))

(define-values (bob-s bob-body bob-ign)
  (post "/api/accounts/create" (hasheq 'name "Bob" 'password "bob-pass-123") admin-session))
(check-equal? bob-s 403)
(check-equal? (hash-ref bob-body 'code "") "seat-limit")

;; ---------- 4. expire the workspace: read-only --------------------------------

(define-values (exp-s exp-body exp-ign)
  (post "/api/platform/workspaces/plan"
        (hasheq 'id default-id 'seats 2 'nodes 0 'expiresAt (- now 60))
        admin-session))
(check-equal? exp-s 200)

(define-values (me2-s me2-body me2-ign) (post "/api/account/me" (hasheq) admin-session))
(check-equal? me2-s 200)
(check-true (hash-ref (hash-ref me2-body 'workspacePlan) 'expired))

;; Sign-in and the read surfaces still work.
(define-values (login-s login-body login-ign)
  (post "/api/account/login" (hasheq 'name "Alice" 'password "alice-pass-123")))
(check-equal? login-s 200)
(define-values (agents-s agents-body agents-ign) (post "/api/agents" (hasheq) admin-session))
(check-equal? agents-s 200)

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

(define-values (invite-s invite-body invite-ign)
  (post "/api/accounts/create" (hasheq 'name "Carol" 'password "carol-pass-123") admin-session))
(check-equal? invite-s 403)
(check-equal? (hash-ref invite-body 'code "") "workspace-expired")

;; ---------- 5. extend: writes restore at once --------------------------------

(define-values (ext-s ext-body ext-ign)
  (post "/api/platform/workspaces/plan"
        (hasheq 'id default-id 'extendDays 30)
        admin-session))
(check-equal? ext-s 200 (format "~s" ext-body))

(define-values (me3-s me3-body me3-ign) (post "/api/account/me" (hasheq) admin-session))
(check-equal? me3-s 200)
(check-false (hash-ref (hash-ref me3-body 'workspacePlan) 'expired))

;; The expired gate is gone: agent creation is no longer refused as expired.
(define-values (agent2-s agent2-body agent2-ign)
  (post "/api/agents/create" (hasheq 'fields (hasheq 'name "Dup" 'engine "doubao")) admin-session))
(check-not-equal? agent2-s 403)
(when agent2-body (check-not-equal? (hash-ref agent2-body 'code "") "workspace-expired"))

(shutdown)
(delete-directory/files root)
