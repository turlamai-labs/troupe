#lang racket/base

;; The operation table: every use case Troupe exposes, once. The CLI and
;; the MCP server are thin adapters over this table (keel/cli,
;; mcp-stdio); the interfaces call the same handlers. Nothing in the
;; table knows which adapter called it.
;;
;;   troupe-cli --help              lists the operations
;;   troupe-cli status             the whole troupe in one value
;;   troupe-cli agents.list       every agent
;;   troupe-cli agents.get id=... one agent, or not-found
;;   troupe-cli chat agent=assistant conversation=c1 text=...
;;                                 one turn, the reply when the engine ends it
;;
;; Permissions are declared per operation ('read / 'write / 'sensitive)
;; and enforced by the adapter's authorization policy, not here.

(require keel/operation
         keel/schema
         keel/value
         racket/format
         racket/string
         (only-in "chat.rkt" chat-turn!)
         (only-in "history.rkt" history-append! history-load)
         "agents.rkt"
         "version.rkt")

(provide troupe-schema
         troupe-operations
         troupe-status
         current-agents
         agents-now
         agents-store!)

;; The schema the operation types reference. Revision bumps whenever a
;; record, enum, parameter or result changes in a way adapters must notice.
(define troupe-schema
  (make-app-schema "io.turlamai.troupe.core" 5
                   #:records
                   (list (schema-record "Agent"
                                        (list (schema-field "id" String)
                                              (schema-field "name" String)
                                              (schema-field "engine" String)
                                              (schema-field "model" String)
                                              (schema-field "state" (reference-type "AgentState"))
                                              (schema-field "description" String)
                                              (schema-field "instructions" String)
                                              (schema-field "archived" Bool)))
                         (schema-record "Status"
                                        (list (schema-field "version" String)
                                              (schema-field "agents" (list-type (reference-type "Agent")))
                                              (schema-field "needs-owner" Int64)))
                         (schema-record "Reply"
                                        (list (schema-field "conversation" String)
                                              (schema-field "text" String)
                                              (schema-field "stopReason" String)))
                         (schema-record "Sent"
                                        (list (schema-field "conversation" String)
                                              (schema-field "state" String)))
                         (schema-record "Message"
                                        (list (schema-field "role" String)
                                              (schema-field "text" String)))
                         (schema-record "Conversation"
                                        (list (schema-field "conversation" String)
                                              (schema-field "state" String)
                                              (schema-field "messages" (list-type (reference-type "Message"))))))
                   #:enums
                   (list (schema-enum "AgentState" '(idle working needs offline))
                         (schema-enum "ConversationState" '(running ended)))))

;; The agent store. The roster lives in a box so a save from a request
;; thread is seen by every thread; current-agents is only an override
;; for tests. The first roster is the stored one, or the fresh-install
;; one when nothing was stored yet.
(define stored-roster (box (or (load-agents) (default-agents))))
(define current-agents (make-parameter #f))
(define (agents-now) (or (current-agents) (unbox stored-roster)))

;; The roster store. Every change replaces one agent in the box and
;; writes the whole file, so two surfaces editing different agents
;; never overwrite each other's agent.
(define (agents-store! m)
  (define others (for/list ([o (in-list (agents-now))] #:unless (string=? (agent-id o) (agent-id m))) o))
  (define agents (append others (list m)))
  (set-box! stored-roster agents)
  (save-agents! agents)
  m)

(define (agents-create! m) (agents-store! m))

;; The ids the owner addresses: agents that are not archived.
(define (find-agent id)
  (for/first ([m (in-list (agents-now))]
              #:unless (agent-archived m)
              #:when (string=? (agent-id m) id))
    m))

;; Archive and restore address the archived ones too.
(define (find-any-agent id)
  (for/first ([m (in-list (agents-now))] #:when (string=? (agent-id m) id)) m))

;; Turns started with chat.send, by conversation: the thread running
;; them. The turn runs on its own so the caller (an engine with a tool
;; timeout) gets an answer at once and reads the conversation later.
(define started-turns (make-hash))

(define (start-turn! m conversation text)
  (define th
    (thread (lambda ()
              (with-handlers ([exn:fail? (lambda (err)
                                           (history-append! conversation
                                                             (hash 'type "error" 'text (exn-message err))))])
                (chat-turn! (agent-engine m) conversation text void #f #f (agent-instructions m))))))
  (hash-set! started-turns conversation th)
  (hash "conversation" conversation "state" (conversation-state conversation)))

(define (conversation-state conversation)
  (define th (hash-ref started-turns conversation #f))
  (if (and th (thread-running? th)) "running" "ended"))

;; The agent struct shadows racket's `agent`, so the test is spelled out.
(define (spoken? e)
  (ormap (lambda (t) (equal? (hash-ref e 'type #f) t)) '("user" "agent" "error")))

(define (conversation-record conversation)
  (define messages
    (for/list ([e (in-list (history-load conversation))]
               #:when (spoken? e))
      (hash "role" (hash-ref e 'type "")
            "text" (hash-ref e 'text ""))))
  (hash "conversation" conversation
        "state" (conversation-state conversation)
        "messages" messages))

(define (agent-record m)
  (hash "id" (agent-id m)
        "name" (agent-name m)
        "engine" (agent-engine m)
        "model" (agent-model m)
        "state" (symbol->string (agent-state m))
        "description" (agent-description m)
        "instructions" (agent-instructions m)
        "archived" (agent-archived m)))

;; The agents every read surface shows: those not archived.
(define (agents-shown) (active-agents (agents-now)))

(define (troupe-status)
  (define agents (agents-shown))
  (hash "version" app-version
        "agents" (map agent-record agents)
        "needs-owner" (length (agents-needing-owner agents))))

(define not-found "not-found")
(define invalid-argument "invalid-argument")

(define troupe-operations
  (make-operation-table
   (list
    (make-operation "status" '() (reference-type "Status")
                    '()
                    #:description "The version, every agent and how many wait for the owner."
                    #:permission 'read
                    #:handler (lambda (_input) (troupe-status)))
    (make-operation "agents.list" '() (list-type (reference-type "Agent"))
                    '()
                    #:description "Every agent with its engine, state and description; archived agents are not listed."
                    #:permission 'read
                    #:handler (lambda (_input) (map agent-record (agents-shown))))
    (make-operation "agents.get"
                    (list (schema-parameter "id" String))
                    (reference-type "Agent")
                    (list not-found)
                    #:description "One agent by id."
                    #:permission 'read
                    #:handler
                    (lambda (input)
                      (define m (find-agent (hash-ref input "id")))
                      (if m
                          (agent-record m)
                          (make-app-error not-found
                                          (format "no agent named ~a" (hash-ref input "id"))
                                          (hash "id" (hash-ref input "id"))))))
    (make-operation "agents.create"
                    (list (schema-parameter "name" String)
                          (schema-parameter "engine" String)
                          (schema-parameter "model" (optional-type String))
                          (schema-parameter "description" (optional-type String))
                          (schema-parameter "instructions" (optional-type String)))
                    (reference-type "Agent")
                    (list invalid-argument)
                    #:description "Add an agent to the troupe and store it. The id is made from the name."
                    #:permission 'write
                    #:handler
                    (lambda (input)
                      (define name (string-trim (hash-ref input "name")))
                      (if (string=? name "")
                          (make-app-error invalid-argument "an agent needs a name" (hash "name" ""))
                          (let ([taken (map agent-id (agents-now))])
                            (agent-record
                             (agents-create!
                              (agent (fresh-agent-id name taken)
                                      name
                                      (hash-ref input "engine")
                                      (or (hash-ref input "model" #f) "default")
                                      'idle
                                      (or (hash-ref input "description" #f) "")
                                      (or (hash-ref input "instructions" #f) "")
                                      #f)))))))
    (make-operation "agents.update"
                    (list (schema-parameter "id" String)
                          (schema-parameter "name" (optional-type String))
                          (schema-parameter "engine" (optional-type String))
                          (schema-parameter "model" (optional-type String))
                          (schema-parameter "description" (optional-type String))
                          (schema-parameter "instructions" (optional-type String))
                          (schema-parameter "archived" (optional-type Bool)))
                    (reference-type "Agent")
                    (list not-found invalid-argument)
                    #:description "Change the stored settings of an agent; a field left out keeps its value."
                    #:permission 'write
                    #:handler
                    (lambda (input)
                      (define m (find-any-agent (hash-ref input "id")))
                      (define given-name (hash-ref input "name" #f))
                      (cond [(not m)
                             (make-app-error not-found (format "no agent named ~a" (hash-ref input "id"))
                                             (hash "id" (hash-ref input "id")))]
                            [(and given-name (string=? (string-trim given-name) ""))
                             (make-app-error invalid-argument "an agent needs a name" (hash "id" (hash-ref input "id")))]
                            [else
                             (agent-record
                              (agents-store!
                               (agent-change m
                                              #:name (or given-name (agent-name m))
                                              #:engine (hash-ref input "engine" (agent-engine m))
                                              #:model (hash-ref input "model" (agent-model m))
                                              #:description (hash-ref input "description" (agent-description m))
                                              #:instructions (hash-ref input "instructions" (agent-instructions m))
                                              #:archived (hash-ref input "archived" (agent-archived m)))))])))
    (make-operation "agents.archive"
                    (list (schema-parameter "id" String))
                    (reference-type "Agent")
                    (list not-found)
                    #:description "Archive an agent. It leaves every list but keeps its conversations; agents.update with archived=false brings it back."
                    #:permission 'write
                    #:handler
                    (lambda (input)
                      (define m (find-any-agent (hash-ref input "id")))
                      (if (not m)
                          (make-app-error not-found (format "no agent named ~a" (hash-ref input "id"))
                                          (hash "id" (hash-ref input "id")))
                          (agent-record (agents-store! (agent-change m #:archived #t))))))
    ;; One turn from the command line: the agent's engine answers in the
    ;; given conversation. Blocks until the turn ends.
    (make-operation "chat"
                    (list (schema-parameter "agent" String)
                          (schema-parameter "conversation" String)
                          (schema-parameter "text" String))
                    (reference-type "Reply")
                    (list not-found)
                    #:description "Hand a message to another agent (its id) in a conversation and wait for its reply. Use this to delegate work to the agent whose role fits; the reply is the text field."
                    #:permission 'write
                    #:handler
                    (lambda (input)
                      (define m (find-agent (hash-ref input "agent")))
                      (if (not m)
                          (make-app-error not-found
                                          (format "no agent named ~a" (hash-ref input "agent"))
                                          (hash "id" (hash-ref input "agent")))
                          (let* ([reply ""]
                                 [result (chat-turn! (agent-engine m) (hash-ref input "conversation") (hash-ref input "text")
                                                     (lambda (piece) (set! reply (string-append reply piece)))
                                                     #f #f (agent-instructions m))])
                            (hash "conversation" (hash-ref input "conversation")
                                  "text" reply
                                  "stopReason" (hash-ref result 'stopReason ""))))))
    ;; The two-step form for engines with a tool timeout: send returns at
    ;; once, read shows the reply once the turn ended.
    (make-operation "chat.send"
                    (list (schema-parameter "agent" String)
                          (schema-parameter "conversation" String)
                          (schema-parameter "text" String))
                    (reference-type "Sent")
                    (list not-found)
                    #:description "Start one turn for an agent in a conversation and return at once; read the conversation later for the reply."
                    #:permission 'write
                    #:handler
                    (lambda (input)
                      (define m (find-agent (hash-ref input "agent")))
                      (if (not m)
                          (make-app-error not-found
                                          (format "no agent named ~a" (hash-ref input "agent"))
                                          (hash "id" (hash-ref input "agent")))
                          (start-turn! m (hash-ref input "conversation") (hash-ref input "text")))))
    (make-operation "conversation.read"
                    (list (schema-parameter "conversation" String))
                    (reference-type "Conversation")
                    '()
                    #:description "The messages of a conversation and whether a turn is still running."
                    #:permission 'read
                    #:handler (lambda (input) (conversation-record (hash-ref input "conversation"))))
                    ) troupe-schema))

