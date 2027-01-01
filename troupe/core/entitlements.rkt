#lang racket/base

;; Workspace entitlements: the plan a workspace runs under (member seats,
;; engine nodes, expiry) and the activation codes that mint plans.
;;
;; The plan lives on the workspace record in workspaces.json:
;;
;;   "plan": {"name": "团队", "seats": 5, "nodes": 2,
;;            "expiresAt": 1735689600, "code": "TRP-XXXXX-XXXXX"}
;;
;; seats and nodes are limits; 0 means unlimited. expiresAt is an epoch
;; second count, or #f when the workspace never expires. `code` records the
;; activation code that bound the plan, if any.
;;
;; Codes live in codes.json at the installation root. A code carries the
;; plan it hands out; once bound to a workspace it is consumed. Revoked
;; codes can never be redeemed.
;;
;; Records written before a field existed load with the default value, so
;; the first read migrates the record; `ensure-plans!` writes the defaults
;; back for workspaces that had none.

(require json
         racket/file
         racket/list
         racket/random
         racket/string
         (only-in "accounts.rkt" troupe-root workspaces-load workspaces-save!))

(provide entitlement-now
         entitlement-current
         internal-plan
         workspace-plan
         workspace-plan-value
         workspace-seats
         workspace-nodes
         workspace-expires-at
         workspace-seat-count
         workspace-expired?
         seat-available?
         node-available?
         workspace-set-plan!
         ensure-plans!
         ;; codes
         codes-load
         codes-list
         code-record
         code-status
         code-usable?
         code-create!
         code-bind!
         code-revoke!
         code-value)

;; The clock the registry reads; tests advance it instead of sleeping.
;; #f means "now": the parameter is captured once at module load, so a
;; long-running server must compare against the live clock instead of the
;; boot time.
(define entitlement-now (make-parameter #f))
(define (entitlement-current) (or (entitlement-now) (current-seconds)))

;; ---------- plans ---------------------------------------------------------------------------

;; The plan every legacy workspace starts with: internal use, no limits,
;; never expires.
(define (internal-plan)
  (hasheq 'name "内部" 'seats 0 'nodes 0 'expiresAt #f 'code #f))

(define (non-negative-int v)
  (if (and (number? v) (exact-integer? v) (>= v 0)) v 0))

(define (truthy-expiry v)
  (if (and (number? v) (exact-integer? v) (> v 0)) v #f))

;; Normalizes the plan stored on a workspace record, filling defaults for
;; fields an older record did not carry.
(define (plan-normalize ws)
  (define p (and (hash? ws) (hash-ref ws 'plan #f)))
  (if (hash? p)
      (hasheq 'name (let ([n (hash-ref p 'name #f)]) (if (non-empty-string? n) n "内部"))
              'seats (non-negative-int (hash-ref p 'seats #f))
              'nodes (non-negative-int (hash-ref p 'nodes #f))
              'expiresAt (truthy-expiry (hash-ref p 'expiresAt #f))
              'code (let ([c (hash-ref p 'code #f)]) (if (string? c) c #f)))
      (internal-plan)))

(define (workspace-plan ws) (plan-normalize ws))

(define (workspace-seats ws) (hash-ref (plan-normalize ws) 'seats 0))
(define (workspace-nodes ws) (hash-ref (plan-normalize ws) 'nodes 0))
(define (workspace-expires-at ws) (hash-ref (plan-normalize ws) 'expiresAt #f))

(define (workspace-seat-count ws)
  (length (for/list ([m (in-list (if (hash? ws) (hash-ref ws 'members '()) '()))]
                     #:when (hash-ref m 'account #f))
            m)))

;; Whether the plan's deadline has passed. A plan without an expiry never
;; expires; a missing workspace record does not count as expired.
(define (workspace-expired? ws [now (entitlement-current)])
  (and ws (let ([e (workspace-expires-at ws)]) (and e (> now e)))))

;; A seat is free when the limit is unlimited (0) or the member count is
;; below it.
(define (seat-available? ws)
  (define seats (workspace-seats ws))
  (or (zero? seats) (< (workspace-seat-count ws) seats)))

;; A node is free when the node limit is unlimited, or fewer than the
;; limit nodes are already registered in the workspace.
(define (node-available? ws node-count)
  (define nodes (workspace-nodes ws))
  (or (zero? nodes) (< node-count nodes)))

;; Replaces a workspace's whole plan. `plan` carries name, seats, nodes and
;; expiresAt; the binding code is kept as given. Returns the updated
;; workspace record, or #f when the workspace is gone.
(define (workspace-set-plan! ws-id plan)
  (define plan*
    (hasheq 'name (let ([n (hash-ref plan 'name #f)]) (if (non-empty-string? n) n "内部"))
            'seats (non-negative-int (hash-ref plan 'seats #f))
            'nodes (non-negative-int (hash-ref plan 'nodes #f))
            'expiresAt (truthy-expiry (hash-ref plan 'expiresAt #f))
            'code (let ([c (hash-ref plan 'code #f)]) (if (string? c) c #f))))
  (define workspaces (workspaces-load))
  (define (match? w) (string=? (hash-ref w 'id "") ws-id))
  (and (for/or ([w (in-list workspaces)] #:when (match? w)) #t)
       (begin
         (workspaces-save!
          (map (lambda (w) (if (match? w) (hash-set w 'plan plan*) w)) workspaces))
         (for/or ([w (in-list (workspaces-load))] #:when (match? w)) w))))

;; Writes the internal default plan onto every workspace record that has
;; none, so legacy installs pick up a plan on first load. Idempotent.
(define (ensure-plans!)
  (define workspaces (workspaces-load))
  (define missing (for/list ([w (in-list workspaces)] #:unless (hash-ref w 'plan #f)) w))
  (when (pair? missing)
    (workspaces-save!
     (map (lambda (w) (if (hash-ref w 'plan #f) w (hash-set w 'plan (internal-plan))))
          workspaces)))
  (void))

;; The plan in the page's shape. `nodes-used` is supplied by the node
;; registry layer; the core count of members is filled here.
(define (workspace-plan-value ws #:nodes-used [nodes-used #f])
  (define p (plan-normalize ws))
  (hash-set* p
             'seatsUsed (workspace-seat-count ws)
             'nodesUsed nodes-used
             'expired (workspace-expired? ws)))

;; ---------- codes ---------------------------------------------------------------------------

(define (codes-file) (build-path (troupe-root) "codes.json"))

(define (codes-load)
  (if (file-exists? (codes-file))
      (with-handlers ([exn:fail? (lambda (_) '())])
        (define j (string->jsexpr (file->string (codes-file))))
        (if (hash? j) (hash-ref j 'codes '()) '()))
      '()))

(define (codes-save! codes)
  (make-directory* (troupe-root))
  (define tmp (path-add-extension (codes-file) ".tmp"))
  (with-output-to-file tmp #:exists 'replace
    (lambda () (display (jsexpr->string (hasheq 'codes codes)))))
  (rename-file-or-directory tmp (codes-file) #t))

(define (codes-list) (codes-load))

;; Unambiguous alphabet: no 0/O, 1/I or L, so a hand-read code cannot be
;; misread. Two groups of five characters, prefixed TRP-.
(define alphabet "ABCDEFGHJKLMNPQRSTUVWXYZ23456789")

(define (random-group n)
  (list->string (for/list ([_ (in-range n)])
                  (string-ref alphabet (modulo (bytes-ref (crypto-random-bytes 1) 0)
                                               (string-length alphabet))))))

(define (make-code)
  (string-append "TRP-" (random-group 5) "-" (random-group 5)))

(define (code=? a b)
  (and (string? a) (string? b) (string=? (string-upcase a) (string-upcase b))))

(define (code-record code)
  (for/first ([c (in-list (codes-load))] #:when (code=? (hash-ref c 'code "") code)) c))

;; unused: not revoked and not bound; used: bound to a workspace;
;; revoked: refused even before use.
(define (code-status c)
  (cond [(hash-ref c 'revoked #f) "revoked"]
        [(hash-ref c 'usedBy #f) "used"]
        [else "unused"]))

;; A code an account can still redeem: known, not revoked, not consumed.
(define (code-usable? code)
  (define c (code-record code))
  (and c (not (hash-ref c 'revoked #f)) (not (hash-ref c 'usedBy #f))))

(define (update-code! code f)
  (define codes (codes-load))
  (define (match? c) (code=? (hash-ref c 'code "") code))
  (and (for/or ([c (in-list codes)] #:when (match? c)) #t)
       (begin (codes-save! (map (lambda (x) (if (match? x) (f x) x)) codes)) #t)))

;; Mints one code carrying the given plan. `plan` is {name, seats, nodes,
;; expiresAt}; `note` is an operator remark. Returns the new record.
(define (code-create! plan [note ""])
  (define code (make-code))
  (define record
    (hasheq 'code code
            'plan (hasheq 'name (let ([n (hash-ref plan 'name #f)]) (if (non-empty-string? n) n "团队"))
                          'seats (non-negative-int (hash-ref plan 'seats #f))
                          'nodes (non-negative-int (hash-ref plan 'nodes #f))
                          'expiresAt (truthy-expiry (hash-ref plan 'expiresAt #f)))
            'note (string-trim (or note ""))
            'created (entitlement-current)
            'usedBy #f
            'workspace #f
            'usedAt #f
            'revoked #f))
  (codes-save! (append (codes-load) (list record)))
  record)

;; Binds the code to the account and workspace that redeemed it. Returns
;; the updated record, or #f when the code cannot be used.
(define (code-bind! code account-id ws-id)
  (define c (code-record code))
  (and (code-usable? code)
       (let ([now (entitlement-current)])
         (update-code!
          code
          (lambda (x) (hash-set* x 'usedBy account-id 'workspace ws-id 'usedAt now)))
         (code-record code))))

(define (code-revoke! code)
  (and (code-record code) (update-code! code (lambda (c) (hash-set c 'revoked #t)))))

;; The record in the page's shape: status derived, plan copied through.
(define (code-value c)
  (hasheq 'code (hash-ref c 'code "")
          'plan (hash-ref c 'plan (hasheq))
          'note (hash-ref c 'note "")
          'created (hash-ref c 'created 0)
          'status (code-status c)
          'usedBy (hash-ref c 'usedBy #f)
          'workspace (hash-ref c 'workspace #f)
          'usedAt (hash-ref c 'usedAt #f)
          'revoked (and (hash-ref c 'revoked #f) #t)))
