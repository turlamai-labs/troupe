#lang racket/base

;; A conversation turn over the ACP client against the stand-in engine:
;; the reply streams back piece by piece, the turn ends with the
;; engine's stop reason, an engine that cannot run yet is refused before
;; any process starts, and cancelling with nothing running is a no-op.

(require rackunit
         racket/file
         racket/list
         "connectors.rkt"
         "history.rkt"
         "memory.rkt"
         (only-in "settings.rkt" current-workspace-instructions-file set-workspace-instructions!)
         racket/runtime-path
         racket/string
         "chat.rkt")

(define-runtime-path fake-agent "../engines/acp-fake-agent.rkt")
(define-runtime-path fake-headless "../engines/headless-fake-agent.rkt")
(define racket-exe (path->string (find-system-path 'exec-file)))

(define work (make-temporary-file "troupe-chat-test-~a" (quote directory)))
(define prompts null)

(parameterize ([current-workspace work]
               [current-history-dir work]
               [current-launcher (lambda (id)
                                   (cond [(equal? id "doubao") (list racket-exe (path->string fake-agent))]
                                         [(equal? id "zcode") (list racket-exe (path->string fake-headless))]
                                         [else #f]))]
               [current-troupe-mcp #f])
  (define chunks null)
  (define result (chat-turn! "doubao" "c1" "ping" (lambda (piece) (set! chunks (append chunks (list piece))))))
  (check-equal? (string-join chunks "") "pong")
  (check-equal? (hash-ref result 'stopReason) "end_turn")
  (check-true (directory-exists? (build-path work "c1")) "the engine got a working directory")

  ;; A second turn in the same conversation reuses the engine session.
  (set! chunks null)
  (check-equal? (hash-ref (chat-turn! "doubao" "c1" "again" (lambda (piece) (set! chunks (append chunks (list piece))))) 'stopReason)
                "end_turn")

  ;; An engine the launcher cannot start here is refused before any
  ;; process starts.
  (check-exn #rx"还不能运行" (lambda () (chat-turn! "claude-code" "c1" "ping" void)))
  (check-exn #rx"还不能运行" (lambda () (chat-turn! "no-such-engine" "c1" "ping" void)))
  ;; The reason is for the owner: which engine, and that it is missing here.
  (check-exn #rx"no-such-engine is not installed on this machine"
             (lambda () (chat-turn! "no-such-engine" "c1" "ping" void)))

  ;; A headless engine runs one process per turn and resumes the session
  ;; of the conversation's first reply.
  (check-equal? (hash-ref (chat-turn! "zcode" "c3" "hi" void) 'text) "fresh")
  (check-equal? (hash-ref (chat-turn! "zcode" "c3" "again" void) 'text) "resumed")

  ;; An engine that cannot start the MCP servers still gets the turn:
  ;; the session is opened again without them (the stand-in refuses
  ;; every session that names a server while FAKE_REFUSE_MCP_SERVERS is
  ;; set).
  (putenv "FAKE_REFUSE_MCP_SERVERS" "1")
  (define refused-chunks null)
  (define refused-result
    (parameterize ([current-troupe-mcp (mcp-stdio-spec "troupe" "not-a-real-server" '())]
                   [current-connectors-file (build-path work "no-connectors.json")])
      (chat-turn! "doubao" "c0" "ping" (lambda (piece) (set! refused-chunks (append refused-chunks (list piece)))))))
  (putenv "FAKE_REFUSE_MCP_SERVERS" "0")
  (check-equal? (string-join refused-chunks "") "pong")
  (check-equal? (hash-ref refused-result 'stopReason) "end_turn")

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
  (define (count-instructions id)
    (count (lambda (e) (equal? (hash-ref e 'type) "instructions")) (history-load id)))
  (check-equal? (types "c1") '("user" "tool" "tool" "agent" "user" "tool" "tool" "agent"))
  (check-equal? (hash-ref (list-ref (history-load "c1") 3) 'text) "pong")
  (check-equal? (types "c2") '("user" "tool" "question" "tool" "agent"))
  (check-equal? (hash-ref (list-ref (history-load "c2") 2) 'answer) "allow")
  (check-equal? (hash-ref (list-ref (history-load "c2") 3) 'status) "completed")
  (check-equal? (types "c3") '("user" "agent" "user" "agent"))

  ;; The agent's standing text goes in front of the first prompt of a
  ;; conversation only, and is recorded once in the history.
  (chat-turn! "doubao" "c4" "first" void #f #f "Be brief.")
  (chat-turn! "doubao" "c4" "second" void #f #f "Be brief.")
  (check-equal? (types "c4") '("instructions" "user" "tool" "tool" "agent" "user" "tool" "tool" "agent"))
  (check-equal? (hash-ref (car (history-load "c4")) 'text) "Be brief.")
  (define sent (file->lines (build-path work "c4" "prompt.txt")))
  (check-equal? sent '("Be brief." "" "---" "" "first" "second"))

  ;; An agent's memory and skills are named in the same standing text,
  ;; once per conversation, so the engine knows where to read and write.
  (parameterize ([current-agents-dir (build-path work "agents")])
    (chat-turn! "doubao" "c5" "first" void #f #f "Be brief." "writer")
    (chat-turn! "doubao" "c5" "second" void #f #f "Be brief." "writer"))
  (define told (car (history-load "c5")))
  (check-equal? (hash-ref told 'type) "instructions")
  (check-regexp-match #rx"^Be brief" (hash-ref told 'text))
  (check-regexp-match (regexp-quote (path->string (build-path work "agents" "writer" "memory"))) (hash-ref told 'text))
  (check-regexp-match (regexp-quote (path->string (build-path work "agents" "writer" "skills"))) (hash-ref told 'text))
  (check-equal? (count-instructions "c5") 1)

  ;; Workspace global instructions go in front of the agent's own standing
  ;; text and its memory/skills notice; with none set, the rules are unchanged.
  (parameterize ([current-agents-dir (build-path work "agents")]
                 [current-workspace-instructions-file (build-path work "global.md")])
    (set-workspace-instructions! "Follow the repo style: write comments in English.")
    (chat-turn! "doubao" "gc1" "first" void #f #f "Be brief." "writer"))
  (define gc1-rules (hash-ref (car (history-load "gc1")) 'text))
  (check-true (string-prefix? gc1-rules "Follow the repo style"))
  (check-regexp-match #rx"Be brief" gc1-rules)
  (check-regexp-match (regexp-quote (path->string (build-path work "agents" "writer" "memory"))) gc1-rules)
  (check-regexp-match #rx"^Follow the repo style[^\n]*\n\n---\n\nBe brief" gc1-rules)

  ;; No global text: the rules start with the agent's own instructions alone.
  (parameterize ([current-agents-dir (build-path work "agents")]
                 [current-workspace-instructions-file (build-path work "no-global.md")])
    (chat-turn! "doubao" "gc2" "first" void #f #f "Be brief." "writer"))
  (define gc2-rules (hash-ref (car (history-load "gc2")) 'text))
  (check-regexp-match #rx"^Be brief" gc2-rules)
  (check-false (regexp-match? #rx"repo style" gc2-rules))

  (check-equal? (history-conversations) '("gc2" "gc1" "c5" "c4" "c2" "c0" "c3" "c1"))

  ;; Conversation control. A fork copies the record up to a point into
  ;; a new conversation; a rewind marks what follows a point as not
  ;; counting any more and the engine's session is dropped, so the next
  ;; turn opens a new one and is told the record that remains.
  (chat-turn! "doubao" "c6" "one" void)
  (chat-turn! "doubao" "c6" "two" void)
  (define forked (history-fork! "c6" 4))
  (check-equal? (map (lambda (e) (hash-ref e 'type)) (history-load forked)) '("user" "tool" "tool" "agent"))
  (check-not-false (member forked (history-conversations)) "the fork is a conversation of its own")
  (check-equal? (history-rewind! "c6" 4) 4)
  (check-equal? (map (lambda (e) (hash-ref e 'type)) (history-load "c6")) '("user" "tool" "tool" "agent"))
  (chat-forget! "c6")
  (chat-turn! "doubao" "c6" "three" void)
  (check-equal? (file->lines (build-path work "c6" "prompt.txt"))
                '("one"
                  "two"
                  "Earlier in this conversation, from the record, so you have the context:"
                  ""
                  "Owner: one"
                  ""
                  "Assistant: pong"
                  ""
                  "---"
                  ""
                  "three"))

  ;; Two turns asked for at once in one conversation run one after the
  ;; other: the second waits for the first, so the record keeps whole
  ;; turns in order.
  (define b-started (make-semaphore 0))
  (define b-thread #f)
  (chat-turn! "doubao" "c7" "a"
              (lambda (piece)
                (check-true (chat-running? "c7") "the turn counts as running while it runs")
                (unless b-thread
                  (set! b-thread (thread (lambda ()
                                           (semaphore-post b-started)
                                           (chat-turn! "doubao" "c7" "b" void))))
                  (semaphore-wait b-started))))
  (check-false (chat-running? "c7") "nothing runs between turns")
  (thread-wait b-thread)
  (check-equal? (map (lambda (e) (hash-ref e 'type)) (history-load "c7"))
                '("user" "tool" "tool" "agent" "user" "tool" "tool" "agent"))
  (check-equal? (for/list ([e (in-list (history-load "c7"))] #:when (equal? (hash-ref e 'type) "user")) (hash-ref e 'text))
                '("a" "b")))

  ;; ---------- per-job model and task skills (node injection) -------------

  (parameterize ([current-workspace work]
                 [current-history-dir work]
                 [current-troupe-mcp #f]
                 [current-connectors-file (build-path work "no-connectors.json")]
                 [current-launcher
                  (lambda (id)
                    (cond [(equal? id "zcode") (list racket-exe (path->string fake-headless))]
                          [(member id '("claude-code" "codex" "doubao"))
                           (list racket-exe (path->string fake-agent))]
                          [else #f]))])

    ;; (a) claude-code: each skill is written under .claude/skills and the
    ;; standing text names that directory.
    (parameterize ([current-agents-dir (build-path work "agents")]
                   [current-turn-options
                    (hasheq 'model "default"
                            'skills (list (hasheq 'name "greet" 'content "Greet the user warmly.")))])
      (chat-turn! "claude-code" "sc1" "hi" void #f #f "Be brief." "writer"))
    (define sc1-dir (build-path work "sc1"))
    (define sc1-skill (build-path sc1-dir ".claude" "skills" "greet" "SKILL.md"))
    (check-true (file-exists? sc1-skill) "the claude-code skill file is written")
    (check-equal? (file->string sc1-skill) "Greet the user warmly.")
    (check-false (directory-exists? (build-path sc1-dir ".agents")))
    (check-false (directory-exists? (build-path sc1-dir ".codex")))
    (check-regexp-match (regexp-quote (path->string (build-path sc1-dir ".claude" "skills")))
                        (hash-ref (car (history-load "sc1")) 'text))

    ;; (b) codex writes both .agents/skills and .codex/skills.
    (parameterize ([current-agents-dir (build-path work "agents")]
                   [current-turn-options
                    (hasheq 'skills (list (hasheq 'name "note" 'content "Take notes.")))])
      (chat-turn! "codex" "sc2" "hi" void #f #f "Be brief." "writer"))
    (check-true (file-exists? (build-path work "sc2" ".agents" "skills" "note" "SKILL.md")))
    (check-true (file-exists? (build-path work "sc2" ".codex" "skills" "note" "SKILL.md")))
    (check-false (directory-exists? (build-path work "sc2" ".claude")))

    ;; (c) an engine without a known skills directory (zcode) inlines the
    ;; markdown in the rules and writes no skill files.
    (parameterize ([current-turn-options
                   (hasheq 'skills (list (hasheq 'name "greet" 'content "Inline greet skill.")))])
      (chat-turn! "zcode" "sc3" "hi" void))
    (check-false (directory-exists? (build-path work "sc3" ".claude")))
    (check-false (directory-exists? (build-path work "sc3" ".agents")))
    (check-false (directory-exists? (build-path work "sc3" ".codex")))
    (define sc3-rules (hash-ref (car (history-load "sc3")) 'text))
    (check-regexp-match #rx"## Skills for this task" sc3-rules)
    (check-regexp-match #rx"### greet" sc3-rules)
    (check-regexp-match #rx"Inline greet skill." sc3-rules)

    ;; (d) no options: nothing is written and the notice keeps the agent's
    ;; own skills directory.
    (parameterize ([current-agents-dir (build-path work "agents")])
      (chat-turn! "doubao" "sc4" "hi" void #f #f "Be brief." "writer"))
    (check-false (file-exists? (build-path work "sc4" ".troupe-skills")))
    (check-false (directory-exists? (build-path work "sc4" ".claude")))
    (check-regexp-match (regexp-quote (path->string (build-path work "agents" "writer" "skills")))
                        (hash-ref (car (history-load "sc4")) 'text))

    ;; (e) claude-code hands the chosen model to the engine through
    ;; ANTHROPIC_MODEL; the fake agent records its environment.
    (parameterize ([current-turn-options (hasheq 'model "claude-sonnet-test")])
      (chat-turn! "claude-code" "sc5" "hi" void))
    (check-regexp-match #rx"ANTHROPIC_MODEL=claude-sonnet-test"
                        (file->string (build-path work "sc5" "env.txt")))

    ;; Codex sends the model on session/new; the fake agent records the params.
    (parameterize ([current-turn-options (hasheq 'model "codex-test")])
      (chat-turn! "codex" "sc6" "hi" void))
    (check-equal? (string-trim (file->string (build-path work "sc6" "model.txt"))) "codex-test")

    ;; A skill that drops off the job is removed from the conversation dir.
    (parameterize ([current-turn-options
                    (hasheq 'skills (list (hasheq 'name "keep" 'content "keep v1")
                                          (hasheq 'name "drop" 'content "drop me")))])
      (chat-turn! "claude-code" "sc7" "one" void))
    (parameterize ([current-turn-options
                    (hasheq 'skills (list (hasheq 'name "keep" 'content "keep v2")))])
      (chat-turn! "claude-code" "sc7" "two" void))
    (check-equal? (file->string (build-path work "sc7" ".claude" "skills" "keep" "SKILL.md")) "keep v2")
    (check-false (directory-exists? (build-path work "sc7" ".claude" "skills" "drop")))

    ;; Invalid skill names are skipped with a warning; valid ones survive.
    (parameterize ([current-turn-options
                    (hasheq 'skills (list (hasheq 'name "Bad_Name!" 'content "no")
                                          (hasheq 'name "ok-skill" 'content "ok body")))])
      (chat-turn! "zcode" "sc8" "hi" void))
    (define sc8-rules (hash-ref (car (history-load "sc8")) 'text))
    (check-regexp-match #rx"### ok-skill" sc8-rules)
    (check-false (regexp-match? #rx"Bad_Name" sc8-rules)))

  ;; ---------- a remote user cancel records an aborted entry -------------------

  (parameterize ([current-remote-claim
                  (lambda (engine-id)
                    (and (equal? engine-id "node-x")
                         (hasheq 'id "n1" 'name "Node" 'engine "doubao")))]
                 [current-remote-start (lambda args "j-remote")]
                 [current-remote-wait
                  (lambda (job-id) (hasheq 'reply "partial" 'stopReason "cancelled"))]
                 [current-remote-cancel (lambda (job-id) #t)]
                 [current-remote-answer (lambda (conv opt) #f)])
    (chat-turn! "node-x" "rc1" "hi" void)
    (define rc1-last (last (history-load "rc1")))
    (check-equal? (hash-ref rc1-last 'type) "aborted")
    (check-equal? (hash-ref rc1-last 'stopReason) "cancelled")
    (check-equal? (hash-ref rc1-last 'text) "partial"))

(delete-directory/files work)
