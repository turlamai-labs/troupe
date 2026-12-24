#lang racket/base

;; Operation table behaviour: every entry answers the declared shape, an
;; unknown agent is a not-found error rather than an exception, and the
;; input check refuses what the schema does not allow.

(require keel/error
         keel/operation
         rackunit
         "ops.rkt")

(define (ok-value name [input (hash)])
  (define result (call-operation troupe-operations name input))
  (check-true (call-result-ok? result) name)
  (call-result-value result))

(check-equal? (operation-table-names troupe-operations)
              '("agents.get" "agents.list" "status"))

(let ([status (ok-value "status")])
  (check-equal? (hash-ref status "version") "0.1.0")
  (check-equal? (length (hash-ref status "agents")) 4)
  ;; The roster is the fresh-install one: only Stagehand waits for the owner.
  (check-equal? (hash-ref status "needs-owner") 1))

(let ([agents (ok-value "agents.list")])
  (check-equal? (hash-ref (car agents) "id") "stagehand")
  (for ([a (in-list agents)])
    (check-true (and (member (hash-ref a "state") '("idle" "working" "needs" "offline")) #t))
    ;; No per-agent capability list travels on the record any more.
    (check-equal? (sort (hash-keys a) string<?) '("engine" "id" "model" "name" "state"))))

(let ([a (ok-value "agents.get" (hash "id" "reviewer"))])
  (check-equal? (hash-ref a "engine") "claude-code"))

(let ([result (call-operation troupe-operations "agents.get" (hash "id" "nobody"))])
  (check-false (call-result-ok? result))
  (check-equal? (app-error-code (call-result-value result)) "not-found"))

;; The retired names are gone from the table, so no adapter can keep
;; advertising them.
(check-false (member "members.list" (operation-table-names troupe-operations)))
(check-false (call-result-ok? (call-operation troupe-operations "members.list" (hash))))

;; Input the schema does not allow is refused before the handler runs.
(check-false (call-result-ok? (call-operation troupe-operations "status" (hash "extra" "x"))))
(check-false (call-result-ok? (call-operation troupe-operations "agents.get" (hash))))
(check-false (call-result-ok? (call-operation troupe-operations "no-such-op" (hash))))
