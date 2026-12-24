#lang racket/base

;; Operation table behaviour: every entry answers the declared shape, an
;; unknown member is a not-found error rather than an exception, and the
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
              '("members.get" "members.list" "status"))

(let ([status (ok-value "status")])
  (check-equal? (hash-ref status "version") "0.1.0")
  (check-equal? (length (hash-ref status "members")) 4)
  (check-true (exact-integer? (hash-ref status "needs-owner"))))

(let ([members (ok-value "members.list")])
  (check-equal? (hash-ref (car members) "id") "stagehand")
  (for ([m (in-list members)])
    (check-true (and (member (hash-ref m "state") '("idle" "working" "needs" "offline")) #t))))

(let ([m (ok-value "members.get" (hash "id" "reviewer"))])
  (check-equal? (hash-ref m "engine") "claude-code"))

(let ([result (call-operation troupe-operations "members.get" (hash "id" "nobody"))])
  (check-false (call-result-ok? result))
  (check-equal? (app-error-code (call-result-value result)) "not-found"))

;; Input the schema does not allow is refused before the handler runs.
(check-false (call-result-ok? (call-operation troupe-operations "status" (hash "extra" "x"))))
(check-false (call-result-ok? (call-operation troupe-operations "members.get" (hash))))
(check-false (call-result-ok? (call-operation troupe-operations "no-such-op" (hash))))
