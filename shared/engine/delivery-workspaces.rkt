#lang racket/base

(require "../../troupe/core/accounts.rkt"
         "../../troupe/core/delivery.rkt"
         "../../troupe/core/entitlements.rkt")

(provide for-each-delivery-workspace)

;; Re-read the registry on every pass. Never resurrect removed accounts,
;; create empty stores, or run a job with another workspace's parameter set.
(define (for-each-delivery-workspace visit)
  (for* ([ws (in-list (workspaces-load))]
         #:unless (workspace-expired? ws)
         [member (in-list (workspace-members ws))]
         [id (in-value (hash-ref member 'account))]
         [wid (in-value (hash-ref ws 'id))]
         #:when (and (account-exists? id)
                     (or (equal? id default-account) (account-record id))
                     (file-exists? (build-path (account-workspace-dir id wid) "delivery.json"))))
    (with-handlers ([exn:fail? (lambda (e) (eprintf "Delivery unavailable for ~a/~a\n" id wid))])
      (with-workspace id wid
        (lambda ()
          (define cfg (delivery-config))
          (when (and cfg (eq? #t (hash-ref cfg 'worker #f))) (visit cfg)))))))
