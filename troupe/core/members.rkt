#lang racket/base

;; A member is a long-lived agent in the troupe: a name, the engine it
;; thinks with, what it is doing right now, and the capabilities its owner
;; has switched on. This module is domain state only — it knows nothing
;; about the WebView, the CLI, MCP or the HTTP server. Every entry ends in
;; the operation table (troupe/core/ops.rkt), which reads this model.
;;
;; State meanings, shared by every surface (sidebar, header, watch list):
;;   idle     nothing to do, waiting for a message or a schedule
;;   working  a turn is running
;;   needs    the member asked the owner something and is waiting
;;   offline  the engine is not signed in / not installed

(provide (struct-out member)
         member-state?
         member-states
         capability?
         capabilities
         default-members
         member->app-value
         members-needing-owner)

(struct member (id name engine model state capabilities) #:transparent
  #:guard
  (lambda (id name engine model state capabilities who)
    (for ([value (in-list (list id name engine model))]
          [label (in-list '("id" "name" "engine" "model"))])
      (unless (and (string? value) (positive? (string-length value)))
        (raise-argument-error who (format "non-empty string for ~a" label) value)))
    (unless (memq state member-states)
      (raise-argument-error who "(or/c 'idle 'working 'needs 'offline)" state))
    (unless (and (list? capabilities) (andmap capability? capabilities))
      (raise-argument-error who "(listof capability?)" capabilities))
    (values id name engine model state capabilities)))

(define member-states '(idle working needs offline))
(define (member-state? value) (and (memq value member-states) #t))

;; Capabilities an owner grants or withdraws per member. A call to a
;; capability that is switched off is refused by the Core, never by the
;; interface (policy.md「核心能力可被 agent 调用」).
(define capabilities '(background-tasks
                       schedules
                       ask-members
                       ask-user
                       artifacts
                       apps
                       write-skills
                       create-members
                       act-for-user))
(define (capability? value) (and (memq value capabilities) #t))

;; The members a fresh install starts with. Assistant is the built-in
;; operations member; the others are examples the owner can rename or
;; delete.
(define (default-members)
  (list
   (member "assistant" "Assistant" "claude-code" "opus" 'needs
           '(background-tasks schedules ask-members ask-user artifacts write-skills))
   (member "reviewer" "Reviewer" "claude-code" "sonnet" 'working
           '(background-tasks artifacts))
   (member "scout" "Scout" "builtin" "deepseek" 'idle
           '(schedules ask-user artifacts write-skills))
   (member "writer" "Writer" "codex" "gpt-5" 'offline
           '(ask-user artifacts))))

;; The canonical wire value: string keys compared with equal?, JSON-shaped,
;; no Racket values.
(define (member->app-value m)
  (hash "id" (member-id m)
          "name" (member-name m)
          "engine" (member-engine m)
          "model" (member-model m)
          "state" (symbol->string (member-state m))
          "capabilities" (map symbol->string (member-capabilities m))))

(define (members-needing-owner members)
  (filter (lambda (m) (memq (member-state m) '(needs))) members))
