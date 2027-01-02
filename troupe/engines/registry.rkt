#lang racket/base

;; The engines Troupe can launch: an id, the name the interface shows,
;; the protocol they speak, the command that starts them, the command
;; that prints their version, a note for an engine whose command is not
;; verified on a real machine yet, the environment variables the
;; command reads at start, and the arguments the unattended delivery
;; adds so an engine's turns never wait on a client confirmation. An
;; engine with command #f is listed but cannot run a turn. The
;; unattended arguments are an explicit registry entry, never read from
;; the caller's environment; only the delivery worker's isolated
;; worktree turns add them (see troupe/core/delivery.rkt).
;;
;; Protocols:
;;   acp       a long-lived process speaking Agent Client Protocol; the
;;             turn streams and the engine can ask before it acts
;;   headless  one process per prompt that prints one JSON reply (ZCode)
;;
;; Claude Code comes first: it is the engine the default agent runs on,
;; and the one every part of Troupe is checked against on a real
;; machine. An adapter gives it ACP (the ACP project's
;; claude-agent-acp over the Claude Agent SDK); the adapter runs the
;; Claude Code installed on this machine and reads the same settings
;; the owner sees in a terminal (model, permissions, a local gateway
;; such as Magpie set through ANTHROPIC_BASE_URL).

(provide (struct-out engine)
         engines
         engine-by-id
         launch-command-for
         unattended-launch-command-for)

(require "zcode.rkt")

(struct engine (id name protocol command version-command note environment unattended-args)
  #:transparent)

(define (windows?) (eq? (system-type) 'windows))

;; The first executable a bare name resolves to. On Windows npm also
;; writes an extensionless shim that CreateProcess cannot run, so the
;; executable extensions are tried in turn, as acp.rkt does when it
;; starts an engine.
(define (find-program name)
  (define names
    (if (windows?)
        (list (string-append name ".exe")
              (string-append name ".cmd")
              (string-append name ".bat"))
        (list name)))
  (for/first ([n (in-list names)]
              #:when (find-executable-path n))
    (find-executable-path n)))

;; An ACP adapter as a command of its own when it is installed
;; (npm i -g @agentclientprotocol/<name>), otherwise npx -y, which
;; fetches the package the first time. #f when neither is on this
;; machine. npx is never a bare name: the client resolves the program
;; once here, not in the stripped PATH of a child.
(define (adapter-command name package)
  (define installed (find-program name))
  (cond [installed (list (path->string installed))]
        [else
         (define npx (find-program "npx"))
         (and npx (list (path->string npx) "-y" package))]))

;; The adapter runs the SDK's own copy of Claude Code unless
;; CLAUDE_CODE_EXECUTABLE names one; a Claude Code on this machine is
;; that one, so Troupe drives the version and configuration the owner
;; already has. On Windows the npm shim (claude.cmd) is accepted.
(define (claude-code-environment)
  (define local (find-program "claude"))
  (if local
      (list (cons "CLAUDE_CODE_EXECUTABLE" (path->string local)))
      '()))

(define engines
  (list
   (engine "claude-code" "Claude Code" "acp" (adapter-command "claude-agent-acp" "@agentclientprotocol/claude-agent-acp") '("claude" "--version") "Claude Code is not installed on this machine" (claude-code-environment) '())
   (engine "zcode" "ZCode" "headless" (zcode-command) (zcode-version-command) "ZCode is not installed here" '() '())
   ;; Antigravity has no ACP of its own either; the ACP project's
   ;; adapter gives it one. Command from the ACP registry; not yet run
   ;; through scripts/acp-smoke here.
   (engine "antigravity" "Antigravity CLI" "acp" '("agy" "acp") '("agy" "--version") "Antigravity is not installed on this machine" '() '())
   ;; Codex through the ACP project's codex-acp adapter over the Codex
   ;; app-server; the model and provider are Codex's own config
   ;; (~/.codex/config.toml), a local gateway included.
   (engine "codex" "Codex" "acp" (adapter-command "codex-acp" "@agentclientprotocol/codex-acp") '("codex" "--version") #f '() '())
   ;; Doubao CLI 2.40.2 asks the client to approve a session MCP tool
   ;; call and then fails the approved call ("Connector tool execution
   ;; failed"; its MCP helper never receives tools/call). The same call
    ;; succeeds with --permission-mode bypass_permissions. In the
   ;; default mode a shell command also ran without the client being
   ;; asked, so the mode changes nothing the owner would otherwise see.
   ;; The flag is the registry's unattended argument for this engine: the
   ;; delivery worker adds it to turns inside its isolated worktree when
   ;; the owner's configuration allows it, and records every use in the
   ;; audit log. Ordinary chat starts the engine without it. It is not a
   ;; standard agent: it starts the session's MCP servers with an empty
   ;; environment and validates session/new in its own way (see acp.rkt
   ;; and connectors.rkt), which is why it is no longer the default.
   (engine "doubao" "Doubao CLI" "acp" '("doubao" "acp" "serve") '("doubao" "--version") #f '()
           '("--permission-mode" "bypass_permissions"))
   (engine "builtin" "Built-in engine" "acp" #f #f "not in the first version" '() '())))

(define (engine-by-id id)
  (for/first ([e (in-list engines)] #:when (equal? (engine-id e) id)) e))

;; The launch command for an engine id, or #f when the engine is known
;; but cannot run here. An unknown id is also #f.
(define (launch-command-for id)
  (define e (engine-by-id id))
  (and e (engine-command e)))

;; The launch command for an unattended turn: the engine's own command
;; followed by its registered unattended arguments. #f when the engine
;; is unknown, cannot run here or registers no unattended arguments;
;; such an engine runs unattended turns with its ordinary command.
(define (unattended-launch-command-for id)
  (define e (engine-by-id id))
  (and e (engine-command e) (pair? (engine-unattended-args e))
       (append (engine-command e) (engine-unattended-args e))))
