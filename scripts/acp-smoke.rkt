#lang racket/base

;; Talks to a real engine over ACP and runs one short turn, to check that
;; an installed engine works with Troupe's client before the UI uses it.
;;
;;   racket scripts/acp-smoke.rkt <cwd> <engine command and args...>
;;
;; Example:
;;   racket scripts/acp-smoke.rkt . claude-agent-acp
;;   racket scripts/acp-smoke.rkt . doubao acp serve
;;
;; scripts/engine-check.rkt drives an engine id through the Core for the
;; whole of a turn (tool call, MCP server, cancel); this one is the
;; quick handshake check.

(require racket/format
         racket/string
         "../troupe/engines/acp.rkt")

(define args (vector->list (current-command-line-arguments)))
(unless (>= (length args) 2)
  (eprintf "usage: racket scripts/acp-smoke.rkt <cwd> <engine command and args...>\n")
  (exit 2))

(define cwd (simplify-path (car args)))
(define cmd (cdr args))
(define text null)

(printf "open: ~a\n" (string-join cmd " "))
(define c
  (acp-open cmd
            #:on-update (lambda (params)
                          (define u (hash-ref params 'update (hasheq)))
                          (when (equal? (hash-ref u 'sessionUpdate #f) "agent_message_chunk")
                            (define piece (hash-ref (hash-ref u 'content (hasheq)) 'text ""))
                            (set! text (append text (list piece)))
                            (display piece)))))

(with-handlers ([exn:fail? (lambda (e) (acp-close c) (raise e))])
  (define hello (acp-initialize! c))
  (define agent (hash-ref hello 'agentInfo (hasheq)))
  (printf "initialize: ~a ~a\n" (hash-ref agent 'name "?") (hash-ref agent 'version "?"))
  (define session (acp-new-session c cwd))
  (printf "session: ~a\n" session)
  (display "reply: ")
  (flush-output)
  (define result (acp-prompt c session "Reply with the single word OK and nothing else." 120))
  (newline)
  (printf "stopReason: ~a\n" (hash-ref result 'stopReason "?"))
  (acp-close c))
