#lang racket/base

;; Platform-level settings that are not tied to one account or workspace:
;; the registration mode ("code" requires an activation code to sign up,
;; "open" lets anyone register), and the bootstrap migration that flags
;; the default account as platform admin.
;;
;; Platform admin is an account-level flag in accounts.json, not a
;; workspace role: only platform admins mint codes and adjust workspace
;; plans. The flag itself lives with the account; this module holds the
;; setting file and the migration that stamps the bootstrap account.

(require json
         racket/file
         (only-in "accounts.rkt" troupe-root account-record account-set-platform-admin!)
         (only-in "account-id.rkt" default-account))

(provide registration-mode
         set-registration-mode!
         platform-admin?
         migrate-platform!)

(define (platform-file) (build-path (troupe-root) "platform.json"))

(define (read-platform)
  (if (file-exists? (platform-file))
      (with-handlers ([exn:fail? (lambda (_) (hasheq))])
        (define j (string->jsexpr (file->string (platform-file))))
        (if (hash? j) j (hasheq)))
      (hasheq)))

(define (write-platform j)
  (make-directory* (troupe-root))
  (define tmp (path-add-extension (platform-file) ".tmp"))
  (with-output-to-file tmp #:exists 'replace
    (lambda () (display (jsexpr->string j))))
  (rename-file-or-directory tmp (platform-file) #t))

;; "code" is the default: sign-up needs a valid activation code.
(define (registration-mode)
  (define m (hash-ref (read-platform) 'registration #f))
  (if (equal? m "open") "open" "code"))

(define (set-registration-mode! mode)
  (unless (member mode '("code" "open"))
    (raise-argument-error 'set-registration-mode! "\"code\" or \"open\"" mode))
  (write-platform (hash-set (read-platform) 'registration mode))
  mode)

(define (platform-admin? id)
  (define a (account-record id))
  (and a (hash-ref a 'platformAdmin #f)))

;; First-load migration: the bootstrap account (`default`) is the platform
;; admin. Existing accounts otherwise stay untouched. Idempotent.
(define (migrate-platform!)
  (define a (account-record default-account))
  (when a (account-set-platform-admin! default-account #t))
  (void))
