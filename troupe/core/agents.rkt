#lang racket/base

;; An agent is a long-lived member of the troupe: a name, the engine it
;; thinks with and what it is doing right now. This module is domain
;; state only — it knows nothing about the WebView, the CLI, MCP or the
;; HTTP server. Every entry ends in the operation table
;; (troupe/core/ops.rkt), which reads this model.
;;
;; There is no per-agent capability list: what an agent may touch follows
;; the engine's own settings (files and commands), so the Core does not
;; carry a second copy of that decision (owner direction 2026-12-24).
;;
;; State meanings, shared by every surface (sidebar, header, watch list):
;;   idle     nothing to do, waiting for a message or a schedule
;;   working  a turn is running
;;   needs    the agent asked the owner something and is waiting
;;   offline  the engine is not signed in / not installed

(provide (struct-out agent)
         agent-state?
         agent-states
         default-agents
         agent->app-value
         agents-needing-owner)

(struct agent (id name engine model state) #:transparent
  #:guard
  (lambda (id name engine model state who)
    (for ([value (in-list (list id name engine model))]
          [label (in-list '("id" "name" "engine" "model"))])
      (unless (and (string? value) (positive? (string-length value)))
        (raise-argument-error who (format "non-empty string for ~a" label) value)))
    (unless (memq state agent-states)
      (raise-argument-error who "(or/c 'idle 'working 'needs 'offline)" state))
    (values id name engine model state)))

(define agent-states '(idle working needs offline))
(define (agent-state? value) (and (memq value agent-states) #t))

;; The agents a fresh install starts with. Stagehand is the built-in
;; operations agent; the others are examples the owner can rename or
;; delete.
(define (default-agents)
  (list
   (agent "stagehand" "Stagehand" "claude-code" "opus" 'needs)
   (agent "reviewer" "Reviewer" "claude-code" "sonnet" 'working)
   (agent "scout" "Scout" "builtin" "deepseek" 'idle)
   (agent "writer" "Writer" "codex" "gpt-5" 'offline)))

;; The canonical wire value: string keys compared with equal?, JSON-shaped,
;; no Racket values.
(define (agent->app-value a)
  (hash "id" (agent-id a)
        "name" (agent-name a)
        "engine" (agent-engine a)
        "model" (agent-model a)
        "state" (symbol->string (agent-state a))))

(define (agents-needing-owner agents)
  (filter (lambda (a) (memq (agent-state a) '(needs))) agents))
