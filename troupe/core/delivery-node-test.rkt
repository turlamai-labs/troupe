#lang racket/base
(require rackunit json racket/file racket/list
         "accounts.rkt" "agents.rkt" "chat.rkt" "delivery.rkt" "skills.rkt")

(define temp (make-temporary-file "delivery-node~a" 'directory))
(define cfg (hasheq 'account "owner" 'repo "owner/demo" 'scope "contract" 'checks '("ci")
                    'files '("lib.rkt") 'inbox "plan"
                    'roles (hasheq 'planner "plan" 'developer "dev" 'repair "dev" 'reviewer "review")))
(define roster
  (for/list ([id '("plan" "dev" "review")])
    (agent id id "node:auto:codex" "chosen" 'idle "" "" #f '("build"))))
(define calls '())
(define (start node engine conv text rules id model skills . sinks)
  (check-equal? (list node engine id model skills) '("one" "codex" "plan" "chosen" ("build")))
  (check-true (hash-ref (current-turn-options) 'strict))
  (set! calls (cons conv calls))
  "job")
(define (wait job)
  (hasheq 'reply (jsexpr->string (hasheq 'title "draft" 'goal "test" 'tasks '("one")
                                          'criteria '("two") 'decision ""))))
(define (check-space)
  (void (create-workspace-skill! "build" "Instructions"))
  (define (say conv text) (void (delivery-message! cfg roster conv text)))
  (check-exn exn:fail? (lambda () (say "a" "idea")))
  (parameterize ([current-remote-claim (lambda (_) (hasheq 'id "one" 'engine "codex"))]
                 [current-remote-start start] [current-remote-wait wait])
    (say "a" "idea")
    (say "a" "clarify")
    (check-equal? (first calls) (second calls))
    (say "b" "other")
    (check-not-equal? (first calls) (second calls))
    (say "a" "取消")
    (say "a" "fresh")
    (check-not-equal? (first calls) (third calls))))
(parameterize ([troupe-root temp] [current-remote-claim #f]
               [current-launcher (lambda (_) (error 'test "local fallback"))]
               [current-delivery-command (lambda args (error 'test "external command"))])
  (with-workspace "owner" "first" check-space)
  (with-workspace "owner" "second" check-space)
  (check-equal? (length (remove-duplicates calls)) 6))
(delete-directory/files temp)
