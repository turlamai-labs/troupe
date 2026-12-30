#lang racket/base

;; The engine registry: Claude Code is the first engine (the default
;; agent runs on it), every engine carries its launch environment as
;; string pairs, and a command names a program path rather than a bare
;; name, so the client resolves .cmd/.bat shims itself.

(require rackunit
         racket/string
         "registry.rkt")

(check-equal? (engine-id (car engines)) "claude-code")
(check-equal? (engine-protocol (engine-by-id "claude-code")) "acp")

(for ([e (in-list engines)])
  (check-true (list? (engine-environment e)) (engine-id e))
  (for ([kv (in-list (engine-environment e))])
    (check-true (pair? kv))
    (check-true (string? (car kv)))
    (check-true (string? (cdr kv)))))

;; A command, when there is one, is a list of strings, and npx is never
;; a bare name: the program is resolved once here, not left to the
;; stripped PATH of a child.
(for ([e (in-list engines)]
      #:when (engine-command e))
  (define cmd (engine-command e))
  (check-true (andmap string? cmd) (engine-id e))
  (check-false (equal? (car cmd) "npx") (engine-id e)))

;; Claude Code goes through the ACP adapter: a command of its own when
;; installed, otherwise npx -y with the package named.
(let ([cmd (engine-command (engine-by-id "claude-code"))])
  (when cmd
    (define via-adapter (regexp-match? #rx"claude-agent-acp" (car cmd)))
    (define via-npx (and (regexp-match? #rx"npx" (car cmd))
                         (andmap (lambda (s) (if (member s cmd) #t #f))
                                 '("-y" "@agentclientprotocol/claude-agent-acp"))))
    (check-true (or via-adapter via-npx) (string-join cmd " "))))

(check-equal? (launch-command-for "no-such-engine") #f)
(check-equal? (launch-command-for "builtin") #f)
(check-equal? (launch-command-for "claude-code") (engine-command (engine-by-id "claude-code")))

;; Unattended arguments are a registry entry: Doubao registers
;; --permission-mode bypass_permissions, every other engine none. The
;; ordinary command never carries them; the unattended command is the
;; ordinary one followed by the registered arguments, and #f for an
;; engine that registers none or cannot run.
(for ([e (in-list engines)])
  (check-true (list? (engine-unattended-args e)) (engine-id e))
  (check-true (andmap string? (engine-unattended-args e)) (engine-id e))
  (when (engine-command e)
    (check-false (member "--permission-mode" (engine-command e)) (engine-id e))))
(check-equal? (launch-command-for "doubao") '("doubao" "acp" "serve"))
(check-equal? (unattended-launch-command-for "doubao")
              '("doubao" "acp" "serve" "--permission-mode" "bypass_permissions"))
(check-false (unattended-launch-command-for "claude-code"))
(check-false (unattended-launch-command-for "builtin"))
(check-false (unattended-launch-command-for "no-such-engine"))
