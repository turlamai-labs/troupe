#lang racket/base

;; Operation table behaviour: every entry answers the declared shape, an
;; unknown member is a not-found error rather than an exception, and the
;; input check refuses what the schema does not allow.

(require keel/error
         keel/operation
         rackunit
         racket/file
         "history.rkt"
         "members.rkt"
         "ops.rkt")

(define (ok-value name [input (hash)])
  (define result (call-operation troupe-operations name input))
  (check-true (call-result-ok? result) name)
  (call-result-value result))

(check-equal? (operation-table-names troupe-operations)
              '("chat" "chat.send" "conversation.read" "members.get" "members.list" "members.save" "status"))

(let ([status (ok-value "status")])
  (check-equal? (hash-ref status "version") "0.1.0")
  (check-equal? (length (hash-ref status "members")) 4)
  (check-true (exact-integer? (hash-ref status "needs-owner"))))

(let ([members (ok-value "members.list")])
  (check-equal? (hash-ref (car members) "id") "assistant")
  (for ([m (in-list members)])
    (check-true (and (memq (string->symbol (hash-ref m "state")) (quote (idle working needs offline))) #t))))

(let ([m (ok-value "members.get" (hash "id" "reviewer"))])
  (check-equal? (hash-ref m "engine") "claude-code"))

(let ([result (call-operation troupe-operations "members.get" (hash "id" "nobody"))])
  (check-false (call-result-ok? result))
  (check-equal? (app-error-code (call-result-value result)) "not-found"))

;; Input the schema does not allow is refused before the handler runs.
(check-false (call-result-ok? (call-operation troupe-operations "status" (hash "extra" "x"))))
(check-false (call-result-ok? (call-operation troupe-operations "members.get" (hash))))
(check-false (call-result-ok? (call-operation troupe-operations "no-such-op" (hash))))

(let ([saved (parameterize ([current-members-file
                             (make-temporary-file "troupe-members~a.json")])
          (ok-value "members.save"
                    (hash "members" (list (hash "id" "reviewer" "name" "Reviewer"
                                               "engine" "claude-code" "model" "default"
                                               "state" "idle" "capabilities" (list)
                                               "role" "code" "instructions" "be brief")
                                         (hash "id" "scout" "name" "Scout"
                                               "engine" "zcode" "model" "glm"
                                               "state" "idle" "capabilities" (list)
                                               "role" "research" "instructions" "")))))])
  (check-equal? (length saved) 2)
  (define r (car saved))
  (check-equal? (hash-ref r "instructions") "be brief")
  (check-equal? (hash-ref r "state") "idle")
  ;; The roster in memory follows the save, and the next list sees it.
  (check-equal? (length (ok-value "members.list")) 2))

;; A conversation is read back as its spoken turns only: tool calls,
;; questions and instructions stay out of what a delegating member sees.
(let ([dir (make-temporary-file "troupe-history~a" 'directory)])
  (parameterize ([current-history-dir dir])
    (history-append! "c1" (hash 'type "instructions" 'text "be brief"))
    (history-append! "c1" (hash 'type "user" 'text "ping"))
    (history-append! "c1" (hash 'type "tool" 'title "search" 'status "completed"))
    (history-append! "c1" (hash 'type "agent" 'text "pong"))
    (history-append! "c1" (hash 'type "error" 'text "engine offline"))
    (define c (ok-value "conversation.read" (hash "conversation" "c1")))
    (check-equal? (hash-ref c "conversation") "c1")
    (check-equal? (hash-ref c "state") "ended")
    (check-equal? (map (lambda (m) (hash-ref m "role")) (hash-ref c "messages"))
                  '("user" "agent" "error"))
    (check-equal? (hash-ref (cadr (hash-ref c "messages")) "text") "pong")))
