#lang racket/base

;; Operation table behaviour: every entry answers the declared shape, an
;; unknown agent is a not-found error rather than an exception, and the
;; input check refuses what the schema does not allow.

(require json
         keel/error
         keel/operation
         rackunit
         racket/file
         "history.rkt"
         "agents.rkt"
         (only-in "memory.rkt" current-agents-dir agent-memory-dir)
         (only-in "skills.rkt" current-skills-dir)
         "apps.rkt"
         "ops.rkt"
         "chat.rkt"
         "connectors.rkt"
         "schedules.rkt"
         "settings.rkt"
         (only-in "delivery.rkt" delivery-file)
         (only-in "version.rkt" app-version))

;; The operations read and write the owner's data directory by default.
;; The test runs on the fresh-install roster and temporary files, so it
;; neither depends on nor changes what is installed on this machine.
(define scratch (make-temporary-file "troupe-ops-test-~a" 'directory))
(define (scratch-file name) (build-path scratch name))
;; The fresh install has one agent; the operations are exercised on a
;; roster of four, as an owner's roster looks after adding members.
(roster-reset!
 (list (agent "assistant" "助理" "claude-code" "default" 'idle "运营" "" #f)
       (agent "reviewer" "Reviewer" "claude-code" "sonnet" 'working "评审" "" #f)
       (agent "scout" "Scout" "zcode" "glm" 'idle "调研" "" #f)
       (agent "writer" "Writer" "codex" "gpt-5" 'offline "文案" "" #f)))
(parameterize ([current-agents-file (scratch-file "agents.json")]
               [current-apps-file (scratch-file "apps.json")]
               [delivery-file (scratch-file "delivery.json")]
               [current-schedules-file (scratch-file "schedules.json")]
               [current-settings-file (scratch-file "settings.json")]
               [current-connectors-file (scratch-file "connectors.json")]
               [current-history-dir scratch]
               [current-workspace scratch]
               [current-troupe-mcp #f])

(define (ok-value name [input (hash)])
  (define result (call-operation troupe-operations name input))
  (check-true (call-result-ok? result) name)
  (call-result-value result))

(check-equal? (operation-table-names troupe-operations)
              '("agents.archive" "agents.create" "agents.delete" "agents.get" "agents.list" "agents.update"
                "apps.archive" "apps.backend" "apps.backend.stop" "apps.call" "apps.change" "apps.create" "apps.get" "apps.list" "apps.pin"
                "apps.restore" "apps.retry" "apps.tools" "apps.update"
                "chat" "chat.send" "conversation.read" "delivery.message" "delivery.tick" "status"))

(let ([status (ok-value "status")])
  (check-equal? (hash-ref status "version") app-version)
  (check-equal? (length (hash-ref status "agents")) 4)
  (check-true (exact-integer? (hash-ref status "needs-owner"))))

(let ([agents (ok-value "agents.list")])
  (check-equal? (hash-ref (car agents) "id") "assistant")
  (for ([m (in-list agents)])
    (check-true (and (memq (string->symbol (hash-ref m "state")) (quote (idle working needs offline))) #t))))

(let ([m (ok-value "agents.get" (hash "id" "reviewer"))])
  (check-equal? (hash-ref m "engine") "claude-code"))

(let ([result (call-operation troupe-operations "agents.get" (hash "id" "nobody"))])
  (check-false (call-result-ok? result))
  (check-equal? (app-error-code (call-result-value result)) "not-found"))

;; Input the schema does not allow is refused before the handler runs.
(check-false (call-result-ok? (call-operation troupe-operations "status" (hash "extra" "x"))))
(check-false (call-result-ok? (call-operation troupe-operations "agents.get" (hash))))
(check-false (call-result-ok? (call-operation troupe-operations "no-such-op" (hash))))

;; Agents are created, changed and archived one at a time against a
;; roster file; an archived agent keeps its record but leaves the list.
(let ([file (make-temporary-file "troupe-agents~a.json")])
  (define (op name . fields)
    (parameterize ([current-agents-file file])
      (ok-value name (apply hash fields))))
  ;; The roster in memory may hold more than the fresh-install agents
  ;; when a stored roster was loaded, so counts are relative to it.
  (define before (length (op "agents.list")))
  (define created (op "agents.create" "name" "Editor" "engine" "codex"
                      "description" "copy and publishing" "instructions" "be brief"))
  (check-true (ormap (lambda (id) (equal? id (hash-ref created "id"))) '("editor" "editor-2" "editor-3" "editor-4" "editor-5" "editor-6")))
  (check-equal? (hash-ref created "description") "copy and publishing")
  (check-false (hash-ref created "archived"))
  ;; The same name again gets its own id instead of colliding.
  (define second (op "agents.create" "name" "Editor" "engine" "codex"))
  (check-true (ormap (lambda (id) (equal? id (hash-ref second "id"))) '("editor" "editor-2" "editor-3" "editor-4" "editor-5" "editor-6" "editor-7")))
  (check-false (equal? (hash-ref second "id") (hash-ref created "id")))
  (op "agents.update" "id" (hash-ref created "id") "name" "Chief" "instructions" "shorter")
  (define listed (op "agents.list"))
  (check-equal? (length listed) (+ before 2))
  (define editor (for/first ([m (in-list listed)] #:when (equal? (hash-ref m "id") (hash-ref created "id"))) m))
  (check-equal? (hash-ref editor "name") "Chief")
  (check-equal? (hash-ref editor "instructions") "shorter")
  (op "agents.archive" "id" (hash-ref second "id"))
  (check-equal? (length (op "agents.list")) (+ before 1))
  ;; An archived agent is still in the file and can be brought back.
  (define stored (map (lambda (r) (hash-ref r 'archived #f)) (call-with-input-file file read-json)))
  (check-equal? (length stored) (+ before 2))
  (check-true (ormap values stored))
  (define back (op "agents.update" "id" (hash-ref second "id") "archived" #f))
  (check-false (hash-ref back "archived"))
  (check-equal? (length (op "agents.list")) (+ before 2))
  ;; The file written by the test is not the owner's roster; leave it as
  ;; it was for the next test run.
  (op "agents.archive" "id" (hash-ref created "id"))
  (op "agents.archive" "id" (hash-ref second "id"))
  ;; An empty name is refused; an unknown agent is not found.
  (check-false (call-result-ok? (parameterize ([current-agents-file file])
                                (call-operation troupe-operations "agents.create" (hash "name" "  " "engine" "codex")))))
  (check-equal? (app-error-code (call-result-value (parameterize ([current-agents-file file])
                                (call-operation troupe-operations "agents.archive" (hash "id" "nobody")))))
                 "not-found"))
  ;; A skill not in the workspace library is refused on create and update.
  (let ([skills-dir (make-temporary-file "troupe-skills~a" 'directory)]
        [agents-file (make-temporary-file "troupe-agents~a.json")])
    (define (run name input)
      (parameterize ([current-agents-file agents-file] [current-skills-dir skills-dir])
        (call-operation troupe-operations name input)))
    (define created (call-result-value (run "agents.create" (hash "name" "Ghost" "engine" "codex"))))
    (check-true (hash? created))
    (define bad-create
      (run "agents.create" (hash "name" "Other" "engine" "codex" "skills" (list "ghost"))))
    (check-false (call-result-ok? bad-create))
    (check-equal? (app-error-code (call-result-value bad-create)) "no-such-skill")
    (define bad-update
      (run "agents.update" (hash "id" (hash-ref created "id") "skills" (list "ghost"))))
    (check-false (call-result-ok? bad-update))
    (check-equal? (app-error-code (call-result-value bad-update)) "no-such-skill"))

;; Delete removes an agent for good, memory and skills included. An
;; agent with conversations is refused: those are kept by archiving.
(let ([dir (make-temporary-file "troupe-delete~a" 'directory)])
  (parameterize ([current-agents-file (scratch-file "agents.json")]
                 [current-history-dir scratch]
                 [current-agents-dir dir])
    (define (op name . fields) (ok-value name (apply hash fields)))
    (define lonely (op "agents.create" "name" "Lonely" "engine" "codex"))
    (define busy (op "agents.create" "name" "Busy" "engine" "codex"))
    (make-directory* (agent-memory-dir (hash-ref lonely "id")))
    (history-append! "c-delete" (hash 'type "user" 'text "ping" 'engine "codex" 'agent (hash-ref busy "id")))
    (define (refused id)
      (app-error-code (call-result-value (call-operation troupe-operations "agents.delete" (hash "id" id)))))
    (check-equal? (refused (hash-ref busy "id")) "invalid-argument")
    (check-equal? (refused "assistant") "invalid-argument")
    (check-equal? (refused "nobody") "not-found")
    (define after (ok-value "agents.delete" (hash "id" (hash-ref lonely "id"))))
    (check-false (ormap (lambda (m) (equal? (hash-ref m "id") (hash-ref lonely "id"))) (hash-ref after "agents")))
    (check-false (directory-exists? (agent-memory-dir (hash-ref lonely "id"))))
    (check-false (ormap (lambda (r) (equal? (hash-ref r 'id) (hash-ref lonely "id")))
                        (call-with-input-file (scratch-file "agents.json") read-json)))))

;; A conversation is read back as its spoken turns only: tool calls,
;; questions and instructions stay out of what a delegating agent sees.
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
    (check-equal? (hash-ref (cadr (hash-ref c "messages")) "text") "pong"))

;; Applications through the table: a directory the agent already wrote
;; becomes an application; a brief starts a turn through the owning
;; agent; errors are declared codes, not exceptions.
(let ([dir (make-temporary-file "troupe-apps~a" 'directory)]
      [apps-file (make-temporary-file "troupe-apps-json~a")])
  (make-directory* (build-path dir "c1" "site"))
  (with-output-to-file (build-path dir "c1" "site" "index.html") #:exists 'replace
    (lambda () (display "<p>one</p>")))
  (define built '())
  (parameterize ([current-history-dir dir]
                 [current-apps-file apps-file]
                 [current-app-build-turn!
                  (lambda (agent conversation text)
                    (set! built (list agent conversation text))
                    (make-directory* (build-path dir "c1" "apps" "brief-one"))
                    (with-output-to-file (build-path dir "c1" "apps" "brief-one" "index.html") #:exists 'replace
                      (lambda () (display "<p>brief</p>"))))])
    (apps-reset!)
    (check-equal? (ok-value "apps.list") '())
    (define site (ok-value "apps.create" (hash "name" "Site" "agent" "assistant" "conversation" "c1" "from" "site")))
    (check-equal? (hash-ref site "status") "ready")
    (check-equal? (hash-ref site "version") 1)
    (check-equal? (hash-ref (ok-value "apps.get" (hash "id" (hash-ref site "id"))) "id") "site")
    (check-equal? (app-error-code (call-result-value
                                  (call-operation troupe-operations "apps.create"
                                                  (hash "name" "Site" "agent" "assistant" "conversation" "c1" "from" "site"))))
                 "invalid-argument")
    (check-equal? (app-error-code (call-result-value
                                  (call-operation troupe-operations "apps.create"
                                                  (hash "name" "Nobody" "agent" "nobody" "conversation" "c1" "from" "site"))))
                 "not-found")
    (define brief (ok-value "apps.create" (hash "name" "Brief One" "agent" "assistant" "conversation" "c1" "brief" "make it")))
    (check-equal? (hash-ref brief "status") "building")
    (let loop ([n 0])
      (when (and (< n 100) (string=? (hash-ref (ok-value "apps.get" (hash "id" (hash-ref brief "id"))) "status") "building"))
        (sleep 0.1)
        (loop (add1 n))))
    (check-equal? built (list "assistant" "c1" (list-ref built 2)))
    (check-regexp-match #rx"apps/brief-one" (list-ref built 2))
    (check-equal? (length (ok-value "apps.list")) 2)
    (check-equal? (hash-ref (ok-value "apps.archive" (hash "id" (hash-ref site "id"))) "archived") #t)
    (check-equal? (length (ok-value "apps.list")) 1)
    ;; Pinning is a property of the record, kept through a save, and
    ;; bringing an archived app back keeps it.
    (let ([p (ok-value "apps.pin" (hash "id" (hash-ref site "id") "pinned" #t))])
      (check-true (and (real? (hash-ref p "pinned")) (positive? (hash-ref p "pinned")))))
    (check-true (positive? (hash-ref (ok-value "apps.get" (hash "id" (hash-ref site "id"))) "pinned")))
    (check-equal? (hash-ref (ok-value "apps.pin" (hash "id" (hash-ref site "id") "pinned" #f)) "pinned") (void))
    (check-equal? (hash-ref (ok-value "apps.archive" (hash "id" (hash-ref site "id") "archived" #f)) "archived") #f)
    (check-equal? (length (ok-value "apps.list")) 2)))))
