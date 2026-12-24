#lang racket/base

;; One turn of a conversation: the member's engine runs it over ACP and
;; the text streams back as it arrives. The engine process and its
;; session are kept per (engine, conversation), so the engine remembers
;; what was said earlier in the same conversation.

(provide chat-turn!
         chat-cancel!
         current-workspace
         current-launcher)

(require racket/file
         racket/string
         "../engines/acp.rkt"
         "../engines/registry.rkt")

;; Where engines work: one directory per conversation, created on first
;; use. Tests and the CLI can move it elsewhere.
(define current-workspace
  (make-parameter (build-path (find-system-path 'pref-dir) "Troupe" "work")))

;; Maps an engine id to its launch command; the registry is the default,
;; tests substitute the stand-in engine.
(define current-launcher (make-parameter launch-command-for))

(define sessions (make-hash))       ; (cons engine-id conversation) -> (list conn session-id)
(define running (make-hash))        ; conversation -> (list conn session-id)
;; Keyed by identity: the conn's mutable fields change during a turn,
;; which would move it under an equal?-based hash.
(define sinks (make-hasheq))          ; conn -> procedure receiving this turn's chunks

(define (conversation-dir conversation)
  (define dir (build-path (current-workspace) conversation))
  (make-directory* dir)
  dir)

(define (engine-unavailable id)
  (define e (engine-by-id id))
  (exn:fail (format "引擎 ~a 还不能运行：~a"
                    (or (and e (engine-name e)) id)
                    (or (and e (engine-note e)) "unknown engine"))
            (current-continuation-marks)))

(define (open-session! engine-id conversation)
  (define key (cons engine-id conversation))
  (define existing (hash-ref sessions key #f))
  (if (and existing (acp-conn-alive? (car existing)))
      existing
      (let* ([e (engine-by-id engine-id)]
             [cmd (and e ((current-launcher) engine-id))])
        (unless cmd (raise (engine-unavailable engine-id)))
        (define c
          (acp-open cmd
                    #:on-update (lambda (params)
                                  (define sink (hash-ref sinks c #f))
                                  (when sink
                                    (define u (hash-ref params 'update (hasheq)))
                                    (when (equal? (hash-ref u 'sessionUpdate #f) "agent_message_chunk")
                                      (sink (hash-ref (hash-ref u 'content (hasheq)) 'text "")))))))
        (with-handlers ([exn:fail? (lambda (err)
                                     (acp-close c)
                                     (raise (if (acp-not-installed? err)
                                                (exn:fail (format "引擎没有装在这台电脑上：~a。到「管理 › 引擎」里看状态。"
                                                                 (engine-name e))
                                                          (current-continuation-marks))
                                                err)))])
          (acp-initialize! c)
          (define entry (list c (acp-new-session c (conversation-dir conversation))))
          (hash-set! sessions key entry)
          entry))))

;; Runs one turn to its end. on-chunk receives each piece of the reply
;; as it arrives; the result is the engine's final value (stopReason).
(define (chat-turn! engine-id conversation text on-chunk)
  (unless (non-empty-string? (string-trim text))
    (raise-argument-error 'chat-turn! "non-empty text" text))
  (define entry (open-session! engine-id conversation))
  (define c (car entry))
  (define sid (cadr entry))
  (hash-set! sinks c on-chunk)
  (hash-set! running conversation entry)
  (with-handlers ([exn:fail? (lambda (err)
                               (hash-remove! sinks c)
                               (hash-remove! running conversation)
                               (raise err))])
    (define result (acp-prompt c sid text 0))
    (hash-remove! sinks c)
    (hash-remove! running conversation)
    result))

;; Stops the turn running in a conversation, if any. Answers #f when
;; nothing was running.
(define (chat-cancel! conversation)
  (define entry (hash-ref running conversation #f))
  (and entry
       (acp-conn-alive? (car entry))
       (begin (acp-cancel! (car entry) (cadr entry)) #t)))
