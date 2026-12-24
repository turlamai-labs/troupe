#lang racket/base

;; A conversation turn over the ACP client against the stand-in engine:
;; the reply streams back piece by piece, the turn ends with the
;; engine's stop reason, an engine that cannot run yet is refused before
;; any process starts, and cancelling with nothing running is a no-op.

(require rackunit
         racket/file
         "history.rkt"
         racket/runtime-path
         racket/string
         "chat.rkt")

(define-runtime-path fake-agent "../engines/acp-fake-agent.rkt")
(define racket-exe (path->string (find-system-path 'exec-file)))

(define work (make-temporary-file "troupe-chat-test-~a" (quote directory)))
(define prompts null)

(parameterize ([current-workspace work]
               [current-history-dir work]
               [current-launcher (lambda (id) (and (equal? id "doubao")
                                                  (list racket-exe (path->string fake-agent))))])
  (define chunks null)
  (define result (chat-turn! "doubao" "c1" "ping" (lambda (piece) (set! chunks (append chunks (list piece))))))
  (check-equal? (string-join chunks "") "pong")
  (check-equal? (hash-ref result 'stopReason) "end_turn")
  (check-true (directory-exists? (build-path work "c1")) "the engine got a working directory")

  ;; A second turn in the same conversation reuses the engine session.
  (set! chunks null)
  (check-equal? (hash-ref (chat-turn! "doubao" "c1" "again" (lambda (piece) (set! chunks (append chunks (list piece))))) 'stopReason)
                "end_turn")

  ;; Listed engines whose launch command is not verified yet.
  (check-exn #rx"还不能运行" (lambda () (chat-turn! "zcode" "c1" "ping" void)))
  (check-exn #rx"还不能运行" (lambda () (chat-turn! "no-such-engine" "c1" "ping" void)))

  (check-false (chat-cancel! "nothing-running"))
  (check-exn exn:fail? (lambda () (chat-turn! "doubao" "c1" "   " void)) "empty text is refused")

  ;; The engine asks before running a tool: the question reaches the
  ;; owner during the turn and the answer goes back to the engine.
  (define asked null)
  (define asked-result
    (chat-turn! "doubao" "c2" "run it" void
                (lambda (q) (set! asked (list q)) (chat-answer! "c2" "allow"))))
  (check-equal? (hash-ref (car asked) 'title) "run make")
  (check-equal? (map (lambda (o) (hash-ref o 'optionId)) (hash-ref (car asked) 'options)) '("allow" "deny"))
  (check-equal? (hash-ref asked-result 'outcome) "allow")

  ;; Every turn lands in the conversation's history, questions included.
  (define (types id) (map (lambda (e) (hash-ref e 'type)) (history-load id)))
  (check-equal? (types "c1") '("user" "agent" "user" "agent"))
  (check-equal? (hash-ref (list-ref (history-load "c1") 1) 'text) "pong")
  (check-equal? (types "c2") '("user" "question" "agent"))
  (check-equal? (hash-ref (list-ref (history-load "c2") 1) 'answer) "allow")
  (check-equal? (history-conversations) '("c2" "c1")))

(delete-directory/files work)
