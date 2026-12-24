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
         (only-in "../../troupe/core/chat.rkt" chat-turn! chat-cancel! chat-answer!)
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

;; The engine a member thinks with; unknown ids fall back to the first member.
(define (member-engine-id id)
  (define all (current-members))
  (define m (or (for/first ([m (in-list all)] #:when (equal? (members:member-id m) id)) m)
                (car all)))
  (members:member-engine m))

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
         (hasheq 'ok #t 'update-available #f)))]

  ;; One turn, streamed: "chunk" carries a piece of the reply as it
  ;; arrives, "done" ends the turn, "error" ends it without a reply.
  [(POST "api/chat" #:returns GValue)
   (chat [agent GString] [conversation GString] [text GString])
   (event-stream-response
    (lambda (send)
      (with-handlers ([exn:fail? (lambda (e) (send 'error (hasheq 'message (exn-message e))))])
        (define result (chat-turn! (member-engine-id agent) conversation text
                                   (lambda (piece) (send 'chunk (hasheq 'text piece)))
                                   (lambda (question) (send 'question question))))
        (send 'done (hasheq 'stopReason (hash-ref result 'stopReason "end_turn"))))))]

  [(POST "api/chat/cancel" #:returns GValue)
   (chat-cancel [conversation GString])
   (hasheq 'ok #t 'cancelled (and (chat-cancel! conversation) #t))]

  [(POST "api/chat/answer" #:returns GValue)
   (chat-answer [conversation GString] [optionId GString])
   (hasheq 'ok #t 'answered (and (chat-answer! conversation optionId) #t))])
