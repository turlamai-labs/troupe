#lang racket/base

;; The ACP client against a stand-in AI tool process: the handshake, a
;; session, a turn whose text arrives through updates, a permission
;; request answered from the client's callback, and a missing engine
;; reported as not installed.

(require rackunit
         racket/runtime-path
         "acp.rkt")

(define-runtime-path fake-agent "acp-fake-agent.rkt")
(define racket-exe (path->string (find-system-path 'exec-file)))

(define chunks null)
(define asked null)
(define c
  (acp-open (list racket-exe (path->string fake-agent))
            #:on-update (lambda (params)
                          (define u (hash-ref params 'update (hasheq)))
                          (when (equal? (hash-ref u 'sessionUpdate #f) "agent_message_chunk")
                            (set! chunks (append chunks (list (hash-ref (hash-ref u 'content) 'text))))))
            #:on-permission (lambda (params)
                             (set! asked (list params))
                             "allow")))

(with-handlers ([exn:fail? (lambda (e) (acp-close c) (raise e))])
  (define hello (acp-initialize! c))
  (check-equal? (hash-ref hello 'protocolVersion) 1)

  (define session (acp-new-session c (current-directory)))
  (check-equal? session "fake-session")

  (define result (acp-prompt c session "ping"))
  (check-equal? (hash-ref result 'stopReason) "end_turn")
  ;; The AI tool saw the owner's choice.
  (check-equal? (hash-ref result 'outcome) "allow")
  (check-equal? chunks '("pong"))
  (check-true (and (pair? asked)
                   (equal? (hash-ref (hash-ref (car asked) 'toolCall) 'toolCallId) "t1")))

  (acp-cancel! c session)
  (acp-close c)
  (check-false (acp-conn-alive? c)))

;; An AI tool whose command is not on this machine fails to open, and the
;; failure is recognisable as "not installed".
(define not-installed
  (with-handlers ([exn:fail? (lambda (e) e)])
    (acp-open (list "troupe-no-such-ai-tool"))))
(check-true (acp-not-installed? not-installed))
