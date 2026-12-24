#lang racket/base

;; Troupe desktop engine — the typed API surface (glaze.rktd
;; schema-module) over the operation table. The desktop routes and the
;; CLI end in the same handlers; this module only adds the session shell
;; (app meta, update check, shell appearance).

(require glaze
         glaze/api-macros
         glaze/types
         (prefix-in core: "../../troupe/core/version.rkt")
         (prefix-in members: "../../troupe/core/members.rkt")
         "../../troupe/core/ops.rkt"
         "updater.rkt")

(provide api
         troupe-app-id
         app-version
         troupe-members
         apply-shell-appearance
         set-shell-appearance-setter!)

(define troupe-app-id "io.glaze.Troupe")
(define app-version core:app-version)

(define (troupe-members) (map members:member->app-value (current-members)))

;; ---------- shell appearance ------------------------------------------
;; The page's theme choice reaches the native title bar through this
;; setter so the two never disagree (design-standard §11).

(define shell-appearance-setter (make-parameter void))

(define (set-shell-appearance-setter! setter)
  (shell-appearance-setter setter))

(define (apply-shell-appearance mode)
  (define normalized
    (cond [(member mode '("system" "light" "dark")) mode]
          [else #f]))
  (if normalized
      (begin ((shell-appearance-setter) normalized)
             (hasheq 'ok #t 'mode normalized))
      (hasheq 'ok #f 'error "unknown mode" 'mode mode)))

;; ---------- routes -----------------------------------------------------

(define-api-routes api
  [(GET "api/health" #:returns (grecord "Health" "ok" GBool
                                        "version" GString))
   (health)
   (hasheq 'ok #t 'version app-version)]

  [(POST "api/app/meta" #:returns GValue)
   (app-meta)
   (hasheq 'name "Troupe" 'version app-version)]

  [(POST "api/members" #:returns GValue)
   (members)
   (hasheq 'ok #t 'members (troupe-members))]

  [(POST "api/app/set-appearance" #:returns GValue)
   (app-set-appearance [mode GString "system"])
   (apply-shell-appearance mode)]

  [(POST "api/app/update-check" #:returns GValue)
   (app-update-check)
   ;; Family notify-and-open semantics: a failed check degrades to "up
   ;; to date", never to a less-verified claim.
   (let ([candidate (check-update-signed app-version)])
     (if candidate
         (hasheq 'ok #t 'update-available #t
                 'version (hash-ref candidate 'version)
                 'url (hash-ref candidate 'url))
         (hasheq 'ok #t 'update-available #f)))])
