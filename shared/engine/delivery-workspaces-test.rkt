#lang racket/base
(require rackunit racket/file json "delivery-workspaces.rkt"
         "../../troupe/core/accounts.rkt" "../../troupe/core/delivery.rkt")
(define root (make-temporary-file "workspace-delivery~a" 'directory))
(parameterize ([troupe-root root])
  (define (save path enabled)
    (call-with-output-file path #:exists 'replace
      (lambda (out) (write-json (hasheq 'worker enabled) out))))
  (save (build-path root "delivery.json") #t)
  (void (migrate-legacy-layout!))
  (define base (find-workspace default-workspace-id))
  (define (extra id) (hash-set base 'id id))
  (workspaces-save! (list base (extra "second") (extra "disabled")
                          (hash-set (extra "expired") 'plan (hasheq 'expiresAt 1))))
  (for ([id '("second" "disabled" "expired")])
    (with-workspace default-account id
      (lambda () (save (delivery-file) (not (equal? id "disabled"))))))
  (define (scan)
    (define ids '())
    (for-each-delivery-workspace
     (lambda (cfg)
       (check-equal? (delivery-config) cfg)
       (set! ids (cons (current-workspace-id) ids))))
    (reverse ids))
  (check-equal? (scan) (list default-workspace-id "second"))
  (workspaces-save! (list (extra "second")))
  (check-equal? (scan) '("second")))
(delete-directory/files root)
