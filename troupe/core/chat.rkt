#lang racket/base

;; One turn of a conversation: the agent's engine runs it over ACP and
;; the text streams back as it arrives. The engine process and its
;; session are kept per (engine, conversation), so the engine remembers
;; what was said earlier in the same conversation.

(provide chat-turn!
         chat-cancel!
         chat-answer!
         chat-running?
         chat-forget!
         current-workspace
         current-launcher
         current-question-timeout
         current-troupe-mcp
         troupe-mcp-spec
         current-remote-claim
         current-remote-start
         current-remote-wait
         current-remote-cancel
         current-remote-answer
         current-node-announce)

(require racket/async-channel
         racket/file
         racket/list
         racket/path
         racket/string
         "account-id.rkt"
         "connectors.rkt"
         "history.rkt"
         "memory.rkt"
         "../engines/acp.rkt"
         "../engines/headless.rkt"
         "../engines/registry.rkt"
         "../engines/zcode.rkt")

;; Troupe's own MCP server (app/mcp.rkt), offered to every ACP session
;; next to the owner's connectors. Through it An agent can read the
;; roster and hand a question to another agent inside its turn. #f
;; turns it off; tests do that so they never start the server.
(define windows? (eq? (system-type 'os) 'windows))

;; The console binary next to the running one: Racket.exe (the GUI
;; binary) has no console to hand to a stdio server on Windows.
(define (racket-next-to bin-dir)
  (build-path bin-dir (if windows? "racket.exe" "racket")))

;; The companion built from app/mcp.rkt by the release workflow; it
;; sits next to the app in the installed layout, where there is no
;; Racket to run a .rkt file. Linux packages (deb, rpm, AppImage) keep
;; the app in bin/ and the companions one level up, so the parent
;; directory is looked in as well.
(define (find-troupe-mcp bin-dir)
  (for/or ([dir (in-list (list bin-dir (build-path bin-dir 'up)))])
    (define candidate (build-path dir (if windows? "troupe-mcp.exe" "troupe-mcp")))
    (and (file-exists? candidate) candidate)))

;; Two layouts run this code. From a source tree the console Racket
;; next to the running one runs app/mcp.rkt; from an installed bundle
;; there is no Racket and no source, so the companion troupe-mcp
;; built from that same file is started instead. bin-dir defaults to
;; the directory of the running executable.
;; The directory of the Racket running this file. Started as `racket
;; main.rkt` the system reports the word `racket`, not its path, and
;; under `racket -e` nothing at all; the executable is looked up then.
(define (running-racket-dir)
  (define exec (find-system-path 'exec-file))
  (cond [(path? exec) (path-only exec)]
        [exec (let ([found (find-executable-path exec)]) (and found (path-only found)))]
        [else #f]))
(define (troupe-mcp-spec [bin-dir (running-racket-dir)])
  (cond
    [(not bin-dir)
     ;; Racket itself cannot be located; the engine reports the spawn
     ;; failure for this one session, the app still starts.
     (mcp-stdio-spec "troupe" "troupe-mcp" '())]
    [else
     (define racket (racket-next-to bin-dir))
     (cond
       [(file-exists? racket)
        (mcp-stdio-spec "troupe" (path->string racket)
                        (list (path->string
                               (simplify-path
                                (build-path (path-only (syntax-source #'here))
                                            ".." ".." "app" "mcp.rkt")))))]
       [else
        ;; Without the companion the engine reports the spawn failure
        ;; for this one session; the app itself still starts.
        (define companion
          (or (find-troupe-mcp bin-dir)
              (build-path bin-dir (if windows? "troupe-mcp.exe" "troupe-mcp"))))
        (mcp-stdio-spec "troupe" (path->string (simplify-path companion)) '())])]))

(define (default-troupe-mcp) (troupe-mcp-spec))

(define current-troupe-mcp (make-parameter (default-troupe-mcp)))

;; Where engines work: one directory per conversation, created on first
;; use. Tests and the CLI can move it elsewhere.
(define current-workspace
  (make-parameter (build-path (find-system-path 'pref-dir) "Troupe" "work")))

;; Maps an engine id to its launch command; the registry is the default,
;; tests substitute the stand-in engine.
(define current-launcher (make-parameter launch-command-for))

;; Remote engine nodes: a claim hook maps an engine id to a node
;; descriptor (list node-id local-engine-id) when the engine runs on a
;; registered node, or #f for a local turn. The other hooks drive that
;; remote job: start it, wait for its outcome, cancel it, and answer its
;; question. The node module installs them; with no installation every
;; turn runs locally.
(define current-remote-claim (make-parameter #f))
(define current-remote-start (make-parameter #f))
(define current-remote-wait (make-parameter #f))
(define current-remote-cancel (make-parameter #f))
(define current-remote-answer (make-parameter #f))

;; Hook called once a turn's remote node is resolved, with the descriptor
;; hash (`id`, `name`, `engine`) before any chunk flows. The HTTP layer
;; uses it to emit the first SSE `node` event; local turns call nothing.
(define current-node-announce (make-parameter #f))

(define sessions (make-hash))       ; (cons engine-id conversation) -> (list conn session-id)
(define running (make-hash))        ; conversation -> (list conn session-id)
(define locks (make-hash))          ; conversation -> semaphore, one turn at a time
(define fresh (make-hash))          ; (cons engine-id conversation) -> #t, session not yet told the record
;; Keyed by identity: the conn's mutable fields change during a turn,
;; which would move it under an equal?-based hash.
(define sinks (make-hasheq))
(define tool-sinks (make-hasheq))      ; conn -> procedure receiving tool calls
(define question-sinks (make-hasheq)) ; conn -> procedure receiving this turn's questions

;; A turn in a conversation runs alone: a second one (a message queued
;; behind the first, a schedule, a bridge) waits for it to end.
(define (conversation-lock conversation)
  (unless (hash-has-key? locks conversation)
    (hash-set! locks conversation (make-semaphore 1)))
  (hash-ref locks conversation))

(define (chat-running? conversation) (hash-has-key? running conversation))

;; Makes the conversation's engine sessions start over: the next turn
;; opens a new session, which is told the record so far (see transcript).
(define (chat-forget! conversation)
  (for ([k (in-hash-keys sessions)]
        #:when (equal? (cdr k) conversation))
    (define entry (hash-ref sessions k))
    (hash-remove! sessions k)
    (unless (eq? (car entry) 'headless) (acp-close (car entry)))))

;; A tool call of the engine: kept in the history as it starts and as
;; it ends, and handed to the interface live. The id lets both the
;; history and the page tell one call from the next.
(define (tool-event! conversation u on-tool)
  (define event (hash 'type "tool"
                      'toolCallId (hash-ref u 'toolCallId "")
                      'title (hash-ref u 'title "")
                      'kind (hash-ref u 'kind "other")
                      'status (hash-ref u 'status "")))
  (history-append! conversation event)
  (when on-tool (on-tool event)))

;; Permission requests from the engine. Reading is allowed without
;; asking; editing and executing go to the owner as a question during the
;; turn. A question nobody answers in time is refused.
(define current-question-timeout (make-parameter 600))
(define questions (make-hash))       ; conversation -> (list id channel)
(define question-seq 0)

(define (first-option options kinds)
  (for/first ([o (in-list options)]
              #:when (member (hash-ref o 'kind #f) kinds))
    (hash-ref o 'optionId #f)))

(define (ask-owner! conversation params on-question)
  (define options (hash-ref params 'options '()))
  (define tool (hash-ref params 'toolCall (hasheq)))
  (define ch (make-async-channel))
  (define id (number->string (begin0 question-seq (set! question-seq (add1 question-seq)))))
  (hash-set! questions conversation (list id ch))
  (on-question (hasheq 'id id
                       'title (hash-ref tool 'title (hash-ref tool 'toolCallId ""))
                       'kind (hash-ref tool 'kind "other")
                       'options (for/list ([o (in-list options)])
                                  (hasheq 'optionId (hash-ref o 'optionId "")
                                          'name (hash-ref o 'name "")
                                          'kind (hash-ref o 'kind "other")))))
  (define answer (sync/timeout (current-question-timeout) ch))
  (hash-remove! questions conversation)
  (define choice (or answer (first-option options '("reject_once" "reject_always"))))
  (history-append! conversation
                    (hash 'type "question" 'title (hash-ref tool 'title "") 'kind (hash-ref tool 'kind "other")
                          'options (for/list ([o (in-list options)]) (hash-ref o 'name ""))
                          'answer (or answer "refused")))
  choice)

(define (permission-choice c conversation params)
  (if (equal? (hash-ref (hash-ref params 'toolCall (hasheq)) 'kind #f) "read")
      (first-option (hash-ref params 'options '()) '("allow_once" "allow_always"))
      (let ([ask (hash-ref question-sinks c #f)])
        (if ask (ask-owner! conversation params ask) #f))))          ; conn -> procedure receiving this turn's chunks

(define (conversation-dir conversation)
  (define dir (build-path (current-workspace) conversation))
  (make-directory* dir)
  dir)

(define (engine-unavailable id)
  (define e (engine-by-id id))
  (exn:fail (format "引擎 ~a 还不能运行：~a"
                    (or (and e (engine-name e)) id)
                    (or (and e (engine-note e)) (format "~a is not installed on this machine" (or (and e (engine-name e)) id))))
            (current-continuation-marks)))

(define (open-session! engine-id conversation [agent-id #f])
  (define key (cons engine-id conversation))
  (define existing (hash-ref sessions key #f))
  (cond
    [(and existing (eq? (car existing) 'headless)) existing]
    [(and existing (acp-conn-alive? (car existing))) existing]
    [else
     (define e (engine-by-id engine-id))
     (define cmd (and e ((current-launcher) engine-id)))
     (unless cmd (raise (engine-unavailable engine-id)))
     (if (equal? (engine-protocol e) "headless")
         ;; A headless engine has no live process between turns; the
         ;; session it resumes is the id of its first reply.
         (let ([entry (list 'headless #f)]) (hash-set! sessions key entry) entry)
         ;; The engine's variables plus the agent's: an engine with
         ;; native memory is pointed at this agent's directory.
         (open-acp-session! e cmd conversation
                            (append (engine-environment e)
                                    (if agent-id (agent-environment engine-id agent-id) '())) agent-id))]))

;; A session that starts in the middle of a conversation (after a
;; rewind, a fork or a restart) is told what was said before, so the
;; engine answers with the earlier turns in mind. Instructions the
;; owner set earlier are repeated as part of the record.
(define (transcript conversation)
  (define parts
    (for/list ([e (in-list (history-load conversation))]
               #:when (member (hash-ref e 'type #f) '("instructions" "user" "agent")))
      (define text (string-trim (hash-ref e 'text "")))
      (and (non-empty-string? text)
           (string-append (case (hash-ref e 'type #f)
                            [("instructions") "Standing instructions given earlier:"]
                            [("user") "Owner:"]
                            [else "Assistant:"])
                          (string-append (if (equal? (hash-ref e 'type #f) "instructions") "\n" " ") text)))))
  (define lines (filter values parts))
  (if (null? lines) ""
      (string-append "Earlier in this conversation, from the record, so you have the context:" (string-join (cons "" lines) "\n\n") "\n\n---\n\n")))

(define (open-acp-session! e cmd conversation environment agent-id)
  (define key (cons (engine-id e) conversation))
  (define c
    (acp-open cmd
              #:environment environment
              #:on-permission (lambda (params) (permission-choice c conversation params))
              #:on-update (lambda (params)
                            (define u (hash-ref params 'update (hasheq)))
                            (define kind (hash-ref u 'sessionUpdate #f))
                            (cond
                              [(equal? kind "agent_message_chunk")
                               (define sink (hash-ref sinks c #f))
                               (when sink (sink (hash-ref (hash-ref u 'content (hasheq)) 'text "")))]
                              [(member kind '("tool_call" "tool_call_update"))
                               (define tools (hash-ref tool-sinks c #f))
                               (when tools (tools u))]))))
        (with-handlers ([exn:fail? (lambda (err)
                                     (acp-close c)
                                     (raise (if (acp-not-installed? err)
                                                (exn:fail (format "引擎没有装在这台电脑上：~a。到「管理 › 引擎」里看状态。"
                                                                 (engine-name e))
                                                          (current-continuation-marks))
                                                err)))])
          (acp-initialize! c)
          ;; Troupe's own server is told which conversation this is, so
          ;; a card an app answers with lands in that conversation.
          (define troupe
            (and (current-troupe-mcp)
                 (hash-set (current-troupe-mcp) 'env
                           (list (hasheq 'name "TROUPE_CONVERSATION" 'value conversation)
                                 (hasheq 'name "TROUPE_ACCOUNT" 'value (current-account))
                                 (hasheq 'name "TROUPE_HISTORY_DIR" 'value (path->string (current-history-dir)))))))
          ;; A server the engine cannot start (a security product holding
          ;; the companion, a missing binary, a connector that hangs) must
          ;; not take the conversation down: the session is asked for again
          ;; with fewer servers — first without Troupe's own, then without
          ;; any. Other failures are raised as they are.
          (define attempts
            (remove-duplicates
             (list (append (if troupe (list troupe) '()) (connectors->mcp (load-connectors)))
                   (connectors->mcp (load-connectors))
                   '())))
          (define (refused-mcp? err)
            (regexp-match? #rx"(?i:mcp)" (exn-message err)))
          (define session
            (let loop ([remaining attempts])
              (with-handlers ([exn:fail?
                               (lambda (err)
                                 (if (and (pair? (cdr remaining)) (refused-mcp? err))
                                     (begin
                                       (eprintf "session/new with MCP servers failed (~a); opening the session without them~a"
                                                (exn-message err) #\newline)
                                       (loop (cdr remaining)))
                                     (raise err)))])
                (acp-new-session c (conversation-dir conversation) (car remaining)))))
          (define entry (list c session))
          (hash-set! sessions key entry)
          (hash-set! fresh key #t)
          entry))

;; Runs one turn to its end. on-chunk receives each piece of the reply
;; as it arrives; on-question receives a permission question the engine
;; asks meanwhile (answered with chat-answer!, refused when no handler
;; is given). The result is the engine's final value (stopReason).
;; instructions is the agent's standing text (role and rules); it goes
;; in front of the first prompt of a conversation and is recorded once in
;; the history, so the owner sees what the engine was told. agent-id
;; names the agent whose memory and skills directories the engine is
;; pointed at (memory.rkt). model and skills are the agent's model and
;; enabled skill names; a remote node receives them in its job payload.
(define (chat-turn! engine-id conversation text on-chunk [on-question #f] [on-tool #f]
                    [instructions ""] [agent-id #f] [model "default"] [skills '()])
  (unless (non-empty-string? (string-trim text))
    (raise-argument-error 'chat-turn! "non-empty text" text))
  ;; One turn at a time in a conversation; a second caller waits here.
  (call-with-semaphore (conversation-lock conversation)
                      (lambda () (turn! engine-id conversation text on-chunk on-question on-tool
                                        instructions agent-id model skills))))

(define (turn! engine-id conversation text on-chunk on-question on-tool instructions
                agent-id model skills)
  (define claim (current-remote-claim))
  (define remote (and claim (claim engine-id)))
  (if remote
      (turn-remote! engine-id remote conversation text on-chunk on-question on-tool
                     instructions agent-id model skills)
      (turn-local! engine-id conversation text on-chunk on-question on-tool instructions agent-id)))

;; The instructions and transcript prefix a remote job carries in its
;; prompt, the same way a local session is told the record first.
(define (remote-lead conversation rules)
  (define told? (for/or ([e (in-list (history-load conversation))])
                  (equal? (hash-ref e 'type #f) "instructions")))
  (string-append
   (if (and (non-empty-string? rules) (not told?))
       (string-append rules "\n\n---\n\n") "")
   (transcript conversation)))

(define (turn-remote! engine-id remote conversation text on-chunk on-question on-tool
                      instructions agent-id model skills)
  (define node-id (hash-ref remote 'id))
  (define local-engine (hash-ref remote 'engine))
  (define announce (current-node-announce))
  (when announce (announce remote))
  (define rules
    (string-trim
     (if agent-id
         (string-append (string-trim instructions)
                        (if (non-empty-string? (string-trim instructions)) "\n\n" "")
                        (agent-notice engine-id agent-id))
         instructions)))
  (define lead (remote-lead conversation rules))
  (when (non-empty-string? lead)
    (history-append! conversation (hash 'type "instructions" 'text rules 'engine engine-id)))
  (history-append! conversation (let ([e (hash 'type "user" 'text text 'engine engine-id)])
                                   (if agent-id (hash-set e 'agent agent-id) e)))
  (define job-id
    ((current-remote-start) node-id local-engine conversation (string-append lead text) rules agent-id
                            model skills on-chunk on-question on-tool))
  (hash-set! running conversation (list 'node job-id))
  (with-handlers ([exn:fail? (lambda (err)
                               (hash-remove! running conversation)
                               (history-append! conversation (hash 'type "error" 'text (exn-message err)))
                               (raise err))])
    (define outcome ((current-remote-wait) job-id))
    (hash-remove! running conversation)
    (define reply (hash-ref outcome 'reply ""))
    (define stop-reason (hash-ref outcome 'stopReason "end_turn"))
    (history-append! conversation (hash 'type "agent" 'text reply 'stopReason stop-reason))
    (hasheq 'stopReason stop-reason 'text reply)))

(define (turn-local! engine-id conversation text on-chunk on-question on-tool instructions agent-id)
  (define entry (open-session! engine-id conversation agent-id))
  (define headless? (eq? (car entry) 'headless))
  (define c (and (not headless?) (car entry)))
  (define sid (cadr entry))
  ;; A session opened just now is told the record first (transcript).
  (define key (cons engine-id conversation))
  (define replay (and (not headless?) (hash-ref fresh key #f)))
  (when replay (hash-remove! fresh key))
  (define rules
    (string-trim
     (if agent-id
         (string-append (string-trim instructions)
                        (if (non-empty-string? (string-trim instructions)) "\n\n" "")
                        (agent-notice engine-id agent-id))
         instructions)))
  (define told? (for/or ([e (in-list (history-load conversation))])
                  (equal? (hash-ref e 'type #f) "instructions")))
  (define lead (string-append
                (if (and (non-empty-string? rules) (not told?))
                    (string-append rules "\n\n---\n\n")
                    "")
                (if replay (transcript conversation) "")))
  (when (non-empty-string? lead)
    (history-append! conversation (hash 'type "instructions" 'text rules 'engine engine-id)))
  ;; The turn is written to the conversation's history as it happens:
  ;; the question first, the reply when the turn ends.
  ;; The question carries the agent that answers it, so the sidebar
  ;; can put the conversation under that agent rather than under the
  ;; first agent on the same engine.
  (history-append! conversation (let ([e (hash 'type "user" 'text text 'engine engine-id)])
                                   (if agent-id (hash-set e 'agent agent-id) e)))
  (define reply "")
  (when c (hash-set! sinks c (lambda (piece) (set! reply (string-append reply piece)) (on-chunk piece))))
  (when c (hash-set! question-sinks c on-question))
  (when c (hash-set! tool-sinks c (lambda (u) (tool-event! conversation u on-tool))))
  (hash-set! running conversation entry)
  (with-handlers ([exn:fail? (lambda (err)
                               (when c (hash-remove! sinks c))
                               (when c (hash-remove! question-sinks c))
                               (when c (hash-remove! tool-sinks c))
                               (hash-remove! running conversation)
                               (history-append! conversation (hash 'type "error" 'text (exn-message err)))
                               (raise err))])
    (define result
      (if headless?
          ;; One process, one reply: the reply is whole when it arrives.
          (let ([cmd ((current-launcher) engine-id)])
            (unless cmd (raise (engine-unavailable engine-id)))
            (define r (headless-turn! cmd (string-append lead text) (conversation-dir conversation) sid (zcode-mode) (zcode-env) conversation))
            (hash-set! sessions (cons engine-id conversation) (list 'headless (hash-ref r 'sessionId sid)))
            (set! reply (hash-ref r 'text ""))
            (on-chunk reply)
            r)
          (acp-prompt c sid (string-append lead text) 0)))
    (history-append! conversation (hash 'type "agent" 'text reply 'stopReason (hash-ref result 'stopReason "")))
    (when c (hash-remove! sinks c))
    (when c (hash-remove! question-sinks c))
    (when c (hash-remove! tool-sinks c))
    (hash-remove! running conversation)
    result))

;; Answers the engine's open question in a conversation with an option
;; id from the question. Answers #f when nothing is being asked.
(define (chat-answer! conversation option-id)
  (define q (hash-ref questions conversation #f))
  (cond
    ;; An async channel: the answer may arrive from inside the question
    ;; callback, before the question starts waiting for it.
    [q (async-channel-put (cadr q) option-id) #t]
    [else (define answer-hook (current-remote-answer))
           (and answer-hook (answer-hook conversation option-id))]))

;; Stops the turn running in a conversation, if any. Answers #f when
;; nothing was running.
(define (chat-cancel! conversation)
  (define entry (hash-ref running conversation #f))
  (and entry
       (cond
         [(eq? (car entry) 'node)
          (define cancel-hook (current-remote-cancel))
          (and cancel-hook (cancel-hook (cadr entry)) #t)]
         [(eq? (car entry) 'headless) (headless-cancel! conversation)]
         [else (and (acp-conn-alive? (car entry))
                    (begin (acp-cancel! (car entry) (cadr entry)) #t))])))
