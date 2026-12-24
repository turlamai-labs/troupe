#lang racket/base

;; The engines Troupe can launch: an id, the name the interface shows,
;; the command that starts the engine in ACP mode and, when the command
;; is not verified on a real machine yet, a note saying so. An engine
;; with command #f is listed but cannot run a turn.

(provide (struct-out engine)
         engines
         engine-by-id
         launch-command-for)
(struct engine (id name command note) #:transparent)

(define engines
  (list
   (engine "doubao" "Doubao CLI" '("doubao" "acp" "serve") #f)
   ;; Documented launch command; not yet run through scripts/acp-smoke.
   (engine "antigravity" "Antigravity CLI" '("agy" "acp") #f)
   (engine "claude-code" "Claude Code" #f "launch command not verified yet")
   (engine "codex" "Codex" #f "launch command not verified yet")
   (engine "zcode" "ZCode" #f "launch command not verified yet")
   (engine "builtin" "Built-in engine" #f "not in the first version")))

(define (engine-by-id id)
  (for/first ([e (in-list engines)] #:when (equal? (engine-id e) id)) e))

;; The launch command for an engine id, or #f when the engine is known
;; but cannot run yet. An unknown id is also #f.
(define (launch-command-for id)
  (define e (engine-by-id id))
  (and e (engine-command e)))
