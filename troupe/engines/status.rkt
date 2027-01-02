#lang racket/base

;; What the engine page shows for each engine: whether it can start here
;; (its launch command resolves), the version it reports, and the command
;; it would run. Version commands are short and bounded in time; an
;; engine that does not answer in time shows no version, never a hang.

(provide engine-statuses)

(require racket/format
         racket/port
         racket/string
         "registry.rkt")

(define version-timeout 8)

;; The trimmed stdout of a command, or #f when it cannot run or does
;; not answer within the timeout.
(define (command-output cmd)
  (with-handlers ([exn:fail? (lambda (_) #f)])
    (define-values (p out in _err) (apply subprocess #f #f #f (car cmd) (cdr cmd)))
    (close-input-port in)
    (define result (make-channel))
    (define reader (thread (lambda ()
                             (with-handlers ([exn:fail? (lambda (_) (channel-put result #f))])
                               (channel-put result (string-trim (port->string out)))))))
    (define v (sync/timeout version-timeout result))
    (unless v (subprocess-kill p #t))
    (kill-thread reader)
    v))

;; Whether a command's program resolves on this machine.
(define (resolves? cmd)
  (and cmd (find-executable-path (car cmd)) #t))

(define (engine->status e)
  (define cmd (engine-command e))
  ;; An engine is installed when its own program resolves: the one the
  ;; version command runs. An adapter the launch command goes through
  ;; (claude-agent-acp for Claude Code) is fetched by npx when missing,
  ;; so its absence does not make the engine "not installed".
  (define installed (or (resolves? (engine-version-command e)) (resolves? cmd)))
  (hasheq 'id (engine-id e)
          'name (engine-name e)
          'protocol (engine-protocol e)
          'installed installed
          'version (let ([v (and installed (engine-version-command e) (command-output (engine-version-command e)))])
                     (or v ""))
          'command (if cmd (string-join (map ~a cmd) " ") "")
          'note (or (engine-note e) "")))

(define (engine-statuses) (map engine->status engines))
