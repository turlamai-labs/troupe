#lang racket/base

;; Platform admin routes. These are gated by the account-level
;; `platformAdmin` flag (see platform.rkt), not by a workspace role: only
;; platform admins mint activation codes, list and revoke them, and adjust
;; another workspace's plan (seats, node limit, expiry).
;;
;; Code plan fields: seats and nodes are limits (0 = unlimited); expiresAt
;; is an epoch second count, or #f when the workspace never expires. A code
;; can carry an absolute `expiresAt`, or `days` from the moment it is
;; created; the workspace plan adjust route accepts an absolute
;; `expiresAt` or `extendDays` added to the current deadline.

(require glaze
         glaze/api-macros
         glaze/types
         json
         racket/string
         (only-in "accounts.rkt" account-name find-workspace workspaces-load)
         (only-in "account-http.rkt" request-account current-http-request)
         (only-in "entitlements.rkt" entitlement-current workspace-plan
                  workspace-plan-value code-value code-create!
                  code-record code-revoke! codes-list workspace-set-plan!)
         (only-in "platform.rkt" platform-admin?)
         (only-in "node-server.rkt" nodes-in-workspace))

(provide platform-routes)

(define day-seconds 86400)

;; Non-negative limit: a missing or negative value means unlimited (0).
(define (limit v) (if (and (number? v) (exact-integer? v) (>= v 0)) v 0))

;; Absolute expiry for a new code: `expiresAt` (epoch) wins; otherwise
;; `days` from now; both absent or non-positive mean never (#f).
(define (code-expiry expires-at days)
  (cond [(and (number? expires-at) (> expires-at 0)) expires-at]
        [(and (number? days) (> days 0)) (+ (entitlement-current) (* days day-seconds))]
        [else #f]))

(define (workspace-members ws) (hash-ref ws 'members '()))

;; One workspace row for the platform admin's list: owner label, member
;; count, and the plan with its current seat and node usage filled in.
(define (ws-admin-value ws)
  (define owner (hash-ref ws 'owner ""))
  (hasheq 'id (hash-ref ws 'id "")
          'name (hash-ref ws 'name "")
          'owner owner
          'ownerName (or (account-name owner) owner)
          'members (length (workspace-members ws))
          'plan (workspace-plan-value ws #:nodes-used (nodes-in-workspace (hash-ref ws 'id "")))))

;; Build the normalized plan a code hands out.
(define (code-plan name seats nodes expires-at days)
  (hasheq 'name (string-trim name)
          'seats (limit seats)
          'nodes (limit nodes)
          'expiresAt (code-expiry expires-at days)))

;; Mint `count` codes on one plan; returns the records.
(define (batch-records count plan note)
  (for/list ([_ (in-range count)]) (code-create! plan note)))

;; Adjust a workspace's plan. Returns the updated workspace row, or #f when
;; the workspace is gone. The binding code and (when neither expiry field
;; is set) the existing deadline are preserved.
(define (adjust-workspace ws name seats nodes expires-at extend-days)
  (define existing (workspace-plan ws))
  (define current-expiry (hash-ref existing 'expiresAt #f))
  (define base-expiry (if (and current-expiry (> current-expiry (entitlement-current)))
                          current-expiry
                          (entitlement-current)))
  (define new-expiry
    (cond [(and (number? expires-at) (> expires-at 0)) expires-at]
          [(and (number? extend-days) (> extend-days 0))
           (+ base-expiry (* extend-days day-seconds))]
          [else current-expiry]))
  (define plan
    (hasheq 'name (if (non-empty-string? (string-trim name))
                      (string-trim name)
                      (hash-ref existing 'name "内部"))
            'seats (limit seats)
            'nodes (limit nodes)
            'expiresAt new-expiry
            'code (hash-ref existing 'code #f)))
  (define updated (workspace-set-plan! (hash-ref ws 'id "") plan))
  (and updated (ws-admin-value updated)))

;; Refusal when the signed-in account is not the platform admin. Returns
;; the 403 response, else #f.
(define (platform-admin-gate req)
  (define id (request-account req))
  (cond
    [(not id) (error-response 401 "account required" "account-required")]
    [(not (platform-admin? id)) (error-response 403 "platform admin only" "forbidden")]
    [else #f]))

(define-api-routes platform-routes
  ;; Mint one activation code carrying a plan. `days` sets the deadline
  ;; that many days out; `expiresAt` sets an absolute epoch deadline; omit
  ;; both for a code that never expires.
  [(POST "api/platform/codes" #:returns GValue)
   (platform-code-create [name GString ""] [seats GInt64 0] [nodes GInt64 0]
                         [expiresAt GInt64 0] [days GInt64 0] [note GString ""])
   (define req (current-http-request))
   (define gate (platform-admin-gate req))
   (if gate
       gate
       (let ([record (code-create! (code-plan name seats nodes expiresAt days)
                                   (string-trim note))])
         (hasheq 'ok #t 'code (code-value record))))]

  ;; Mint a batch of `count` codes on the same plan, 1..50 per call.
  [(POST "api/platform/codes/batch" #:returns GValue)
   (platform-code-batch [count GInt64 1] [name GString ""] [seats GInt64 0]
                        [nodes GInt64 0] [expiresAt GInt64 0] [days GInt64 0]
                        [note GString ""])
   (define req (current-http-request))
   (define gate (platform-admin-gate req))
   (define invalid-count (or (< count 1) (> count 50)))
   (if gate
       gate
       (if invalid-count
           (error-response 400 "count must be between 1 and 50" "invalid-count")
           (let ([records (batch-records count
                                         (code-plan name seats nodes expiresAt days)
                                         (string-trim note))])
             (hasheq 'ok #t 'codes (map code-value records)))))]

  ;; Every code, newest first, with status and the account/workspace it
  ;; bound to when used.
  [(POST "api/platform/codes/list" #:returns GValue)
   (platform-codes-list)
   (define req (current-http-request))
   (define gate (platform-admin-gate req))
   (if gate
       gate
       (hasheq 'ok #t 'codes (map code-value (reverse (codes-list)))))]

  ;; Revoke a code: it can never be redeemed afterwards, whether unused or
  ;; already bound.
  [(POST "api/platform/codes/revoke" #:returns GValue)
   (platform-codes-revoke [code GString])
   (define req (current-http-request))
   (define gate (platform-admin-gate req))
   (define target (code-record code))
   (if gate
       gate
       (if target
           (begin (code-revoke! code)
                  (hasheq 'ok #t 'code (code-value (code-record code))))
           (error-response 404 "no such code" "not-found")))]

  ;; All workspaces with their plan and current usage, for the admin's
  ;; adjust view.
  [(POST "api/platform/workspaces" #:returns GValue)
   (platform-workspaces)
   (define req (current-http-request))
   (define gate (platform-admin-gate req))
   (if gate
       gate
       (hasheq 'ok #t 'workspaces (map ws-admin-value (workspaces-load))))]

  ;; Adjust an existing workspace's plan: seat and node limits, and the
  ;; expiry. `expiresAt` sets an absolute deadline; `extendDays` pushes the
  ;; current deadline (or now) out that many days; omit both to keep the
  ;; existing deadline. The binding code is preserved. Extending restores
  ;; an expired workspace immediately.
  [(POST "api/platform/workspaces/plan" #:returns GValue)
   (platform-workspace-plan [id GString] [name GString ""] [seats GInt64 0]
                            [nodes GInt64 0] [expiresAt GInt64 0]
                            [extendDays GInt64 0])
   (define req (current-http-request))
   (define gate (platform-admin-gate req))
   (define ws (find-workspace id))
   (if gate
       gate
       (if (not ws)
           (error-response 404 "no such workspace" "not-found")
           (let ([updated (adjust-workspace ws name seats nodes expiresAt extendDays)])
             (if updated
                 (hasheq 'ok #t 'workspace updated)
                 (error-response 404 "no such workspace" "not-found")))))])
