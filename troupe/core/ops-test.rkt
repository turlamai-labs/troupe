#lang racket/base

;; Operation table behaviour: every entry answers the declared shape, an
;; unknown member is a not-found error rather than an exception, and the
;; input check refuses what the schema does not allow.

(require json
         keel/error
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
              '("chat" "chat.send" "conversation.read" "members.archive" "members.create" "members.get" "members.list" "members.update" "status"))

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

;; Members are created, changed and archived one at a time against a
;; roster file; an archived member keeps its record but leaves the list.
(let ([file (make-temporary-file "troupe-members~a.json")])
  (define (op name . fields)
    (parameterize ([current-members-file file])
      (ok-value name (apply hash fields))))
  ;; The roster in memory may hold more than the fresh-install members
  ;; when a stored roster was loaded, so counts are relative to it.
  (define before (length (op "members.list")))
  (define created (op "members.create" "name" "Editor" "engine" "codex"
                      "description" "copy and publishing" "instructions" "be brief"))
  (check-true (ormap (lambda (id) (equal? id (hash-ref created "id"))) '("editor" "editor-2" "editor-3" "editor-4" "editor-5" "editor-6")))
  (check-equal? (hash-ref created "description") "copy and publishing")
  (check-false (hash-ref created "archived"))
  ;; The same name again gets its own id instead of colliding.
  (define second (op "members.create" "name" "Editor" "engine" "codex"))
  (check-true (ormap (lambda (id) (equal? id (hash-ref second "id"))) '("editor" "editor-2" "editor-3" "editor-4" "editor-5" "editor-6" "editor-7")))
  (check-false (equal? (hash-ref second "id") (hash-ref created "id")))
  (op "members.update" "id" (hash-ref created "id") "name" "Chief" "instructions" "shorter")
  (define listed (op "members.list"))
  (check-equal? (length listed) (+ before 2))
  (define editor (for/first ([m (in-list listed)] #:when (equal? (hash-ref m "id") (hash-ref created "id"))) m))
  (check-equal? (hash-ref editor "name") "Chief")
  (check-equal? (hash-ref editor "instructions") "shorter")
  (op "members.archive" "id" (hash-ref second "id"))
  (check-equal? (length (op "members.list")) (+ before 1))
  ;; An archived member is still in the file and can be brought back.
  (define stored (map (lambda (r) (hash-ref r 'archived #f)) (call-with-input-file file read-json)))
  (check-equal? (length stored) (+ before 2))
  (check-true (ormap values stored))
  (define back (op "members.update" "id" (hash-ref second "id") "archived" #f))
  (check-false (hash-ref back "archived"))
  (check-equal? (length (op "members.list")) (+ before 2))
  ;; The file written by the test is not the owner's roster; leave it as
  ;; it was for the next test run.
  (op "members.archive" "id" (hash-ref created "id"))
  (op "members.archive" "id" (hash-ref second "id"))
  ;; An empty name is refused; an unknown member is not found.
  (check-false (call-result-ok? (parameterize ([current-members-file file])
                                (call-operation troupe-operations "members.create" (hash "name" "  " "engine" "codex")))))
  (check-equal? (app-error-code (call-result-value (parameterize ([current-members-file file])
                                (call-operation troupe-operations "members.archive" (hash "id" "nobody")))))
                 "not-found"))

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
