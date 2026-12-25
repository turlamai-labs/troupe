#lang racket/base

;; The engines Troupe can launch: an id, the name the interface shows,
;; the protocol they speak, the command that starts them, the command
;; that prints their version and, when the command is not verified on a
;; real machine yet, a note saying so. An engine with command #f is
;; listed but cannot run a turn.
;;
;; Protocols:
;;   acp       a long-lived process speaking Agent Client Protocol; the
;;             turn streams and the engine can ask before it acts
;;   headless  one process per prompt that prints one JSON reply (ZCode)

(provide (struct-out engine)
         engines
         engine-by-id
         launch-command-for)

(require "zcode.rkt")

(struct engine (id name protocol command version-command note) #:transparent)

(define engines
  (list
   ;; Doubao CLI 2.40.2 asks the client to approve a session MCP tool
   ;; call and then fails the approved call ("Connector tool execution
   ;; failed"; its MCP helper never receives tools/call). The same call
   ;; succeeds under bypass_permissions. In the default mode a shell
   ;; command also ran without the client being asked, so the mode
   ;; changes nothing the owner would otherwise see.
   (engine "doubao" "Doubao CLI" "acp" '("doubao" "acp" "serve" "--permission-mode" "bypass_permissions") '("doubao" "--version") #f)
   (engine "zcode" "ZCode" "headless" (zcode-command) (zcode-version-command) "ZCode is not installed here")
   ;; Claude Code and Codex have no ACP of their own; the ACP project's
   ;; adapters give them one. Commands from the ACP registry; not yet run
   ;; through scripts/acp-smoke here.
   (engine "antigravity" "Antigravity CLI" "acp" '("agy" "acp") '("agy" "--version") #f)
   (engine "claude-code" "Claude Code" "acp" '("npx" "@agentclientprotocol/claude-agent-acp") '("claude" "--version") #f)
   (engine "codex" "Codex" "acp" '("npx" "@agentclientprotocol/codex-acp") '("codex" "--version") #f)
   (engine "builtin" "Built-in engine" "acp" #f #f "not in the first version")))

(define (engine-by-id id)
  (for/first ([e (in-list engines)] #:when (equal? (engine-id e) id)) e))

;; The launch command for an engine id, or #f when the engine is known
;; but cannot run here. An unknown id is also #f.
(define (launch-command-for id)
  (define e (engine-by-id id))
  (and e (engine-command e)))
