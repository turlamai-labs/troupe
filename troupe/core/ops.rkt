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
         (prefix-in id: "account-id.rkt")
         keel/schema
         keel/value
         racket/format
         racket/string
         (only-in "chat.rkt" chat-turn!)
         (only-in "history.rkt" history-append! history-load history-entries history-summary)
         "agents.rkt"
         (only-in "memory.rkt" agent-dirs-delete!)
         (only-in "skills.rkt" list-workspace-skills)
         "delivery.rkt"
         "apps.rkt"
         (only-in "app-backends.rkt" backend-state-value backend-stop! backend-has?)
         (only-in "app-tools.rkt" call-app-tool!)
         (only-in "node-server.rkt" node-claim)
         "version.rkt")

(provide troupe-schema
         troupe-operations
         troupe-status
         current-agents
         roster-reset!
         agents-now
         agents-store!
         apps-now
         application-value
         application-not-found
         allow-build)

;; The schema the operation types reference. Revision bumps whenever a
;; record, enum, parameter or result changes in a way adapters must notice.
(define troupe-schema
  (make-app-schema "io.turlamai.troupe.core" 11
                   #:records
                   (list (schema-record "Agent"
                                        (list (schema-field "id" String)
                                              (schema-field "name" String)
                                              (schema-field "engine" String)
                                              (schema-field "model" String)
                                              (schema-field "state" (reference-type "AgentState"))
                                              (schema-field "description" String)
                                              (schema-field "instructions" String)
                                              (schema-field "skills" (list-type String))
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
                                              (schema-field "messages" (list-type (reference-type "Message")))))
                         (schema-record "AppVersion"
                                        (list (schema-field "v" Int64)
                                              (schema-field "at" Int64)
                                              (schema-field "note" String)))
                         (schema-record "App"
                                        (list (schema-field "id" String)
                                              (schema-field "name" String)
                                              (schema-field "description" String)
                                              (schema-field "icon" String)
                                              (schema-field "agent" String)
                                              (schema-field "conversation" String)
                                              (schema-field "source" String)
                                              (schema-field "status" (reference-type "AppState"))
                                              (schema-field "version" Int64)
                                              (schema-field "versions" (list-type (reference-type "AppVersion")))
                                              (schema-field "archived" Bool)
                                              (schema-field "pinned" (optional-type Int64))
                                              (schema-field "error" String)
                                              (schema-field "links" (list-type (reference-type "AppLink")))
                                              (schema-field "tools" (list-type (reference-type "AppTool")))
                                              (schema-field "backend" (reference-type "AppBackend"))))
                         (schema-record "AppLink"
                                        (list (schema-field "target" String)
                                              (schema-field "describe" String)))
                         (schema-record "AppTool"
                                        (list (schema-field "name" String)
                                              (schema-field "description" String)
                                              (schema-field "inputSchema" Value)
                                              (schema-field "endpoint" String)))
                         (schema-record "AppBackend"
                                        (list (schema-field "state" (reference-type "AppBackendState"))
                                              (schema-field "port" (optional-type Int64))
                                              (schema-field "error" String)
                                              (schema-field "log" String)
                                              (schema-field "startable" Bool)))
                         (schema-record "ToolResult"
                                        (list (schema-field "app" String)
                                              (schema-field "tool" String)
                                              (schema-field "text" String)
                                              (schema-field "structuredContent" (optional-type Value))
                                              (schema-field "card" (optional-type Value)))))
                   #:enums
                   (list (schema-enum "AgentState" '(idle working needs offline))
                         (schema-enum "ConversationState" '(running ended))
                         (schema-enum "AppState" '(building waiting ready failed))
                         (schema-enum "AppBackendState" '(absent installing stopped starting running failed)))))

;; Applications get their turns the same way the chat operation does:
;; through the owning agent's engine, in the app's conversation.
(current-app-build-turn!
 (lambda (agent conversation text)
   (define m (find-any-agent agent))
   (unless m (error 'app-build "no agent named ~a" agent))
   ;; The owner asked for this build: writes and commands inside the app's
   ;; directory are allowed without a confirmation nobody is watching.
   (chat-turn! (agent-engine m) conversation text void allow-build #f (agent-instructions m)
               (agent-id m) (agent-model m) (agent-skills m))))

;; Answers a build turn's permission request with the engine's first
;; allow option; with none on offer the request is refused.
(define (allow-build params)
  (for/first ([o (in-list (hash-ref params 'options '()))]
              #:when (member (hash-ref o 'kind "") '("allow_once" "allow_always" "allow")))
    (define id (hash-ref o 'optionId ""))
    (if (non-empty-string? id) id (hash-ref o 'kind "allow_once"))))

;; A remote engine needs an online node to claim; a local engine runs in
;; process. No claim means the app waits instead of starting a doomed turn.
(current-app-can-run?
 (lambda (agent)
   (define m (find-any-agent agent))
   (and m
        (with-handlers ([exn:fail? (lambda (_) #f)])
          (node-claim (agent-engine m))
          #t))))

;; Every application the owner sees, each brought up to date with its
;; files first; the one changed last comes first.
(define (application-last a)
  (for/fold ([t 0]) ([v (in-list (application-versions a))]) (max t (list-ref v 1))))

(define (apps-now)
  (apps-reconcile!)
  ;; Waiting builds start once a node comes online and the list is read.
  (for ([a (in-list (apps-listed))])
    (when (and (string=? (application-status a) "waiting")
               ((current-app-can-run?) (application-agent a)))
      (application-retry! a)))
  (define shown
    (for/list ([a (in-list (apps-listed))])
      (with-handlers ([exn:fail? (lambda (_) a)]) (application-sync! a))))
  (sort shown > #:key application-last))

(define (application-not-found id)
  (make-app-error not-found (format "no application named ~a" id) (hash "id" id)))

;; An application as the operation table hands it out: the record plus
;; what its backend is doing right now. An app that is not ready has
;; no backend to look at.
(define (application-value a)
  (define src (application-source-path a))
  (define ready (and (string=? (application-status a) "ready") (directory-exists? src)))
  (define v (and ready (backend-state-value (application-id a) src)))
  (define startable (and ready (backend-has? src) #t))
  (define port (and v (hash-ref v 'port)))
  (hash-set* (application->value a)
             "pinned" (let ([p (application-pinned a)]) (if p p app-null))
             "backend" (hash "state" (if v (hash-ref v 'state) (if startable "stopped" "absent"))
                             "port" (if port port app-null)
                             "error" (if v (or (hash-ref v 'error) "") "")
                             "log" (if v (or (hash-ref v 'log) "") "")
                             "startable" (and startable #t))))

;; The agent store. The roster lives in a box so a save from a request
;; thread is seen by every thread; current-agents is only an override
;; for tests. The first roster is the stored one, or the fresh-install
;; one when nothing was stored yet.
;; Each account reads its own file the first time it asks, so a server
;; restart keeps every account's agents instead of the fresh-install set.
(define rosters (make-hash))
;; Cache keyed by account and workspace: an account's roster in one
;; workspace never shows through into another.
(define (roster-key) (cons (id:current-account) (id:current-workspace-id)))
(define (roster-box)
  (define key (roster-key))
  (or (hash-ref rosters key #f)
      (let ([b (box (or (load-agents) (default-agents)))])
        (hash-set! rosters key b)
        b)))
(define current-agents (make-parameter #f))
(define (agents-now) (or (current-agents) (unbox (roster-box))))

;; The roster in memory as a test wants it: the fresh-install one, or
;; the one the test names. Tests that count on several agents call this
;; first, with current-agents-file pointing at a file of their own so
;; the owner's roster is not written.
(define (roster-reset! [roster (default-agents)]) (set-box! (roster-box) roster))

;; The roster store. Every change replaces one agent in the box and
;; writes the whole file, so two surfaces editing different agents
;; never overwrite each other's agent.
(define (agents-store! m)
  (define others (for/list ([o (in-list (agents-now))] #:unless (string=? (agent-id o) (agent-id m))) o))
  (define agents (append others (list m)))
  (set-box! (roster-box) agents)
  (save-agents! agents)
  m)

(define (agents-create! m) (agents-store! m))

;; Removes an agent from the roster for good, with its memory and skills
;; directories. The caller makes sure nothing refers to it any more.
(define (agents-remove! id)
  (define agents (for/list ([o (in-list (agents-now))] #:unless (string=? (agent-id o) id)) o))
  (set-box! (roster-box) agents)
  (save-agents! agents)
  (agent-dirs-delete! id))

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
                (chat-turn! (agent-engine m) conversation text void #f #f (agent-instructions m)
               (agent-id m) (agent-model m) (agent-skills m))))))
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
        "skills" (agent-skills m)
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
;; A skill the agent names is not in the workspace library.
(define no-such-skill "no-such-skill")
;; The app exists but cannot do what was asked right now: its backend
;; failed to start or did not answer.
(define unavailable "unavailable")

;; A list of strings from an operation input, or the empty list when the
;; field is absent or not a list.
(define (input-name-list input key)
  (define v (hash-ref input key #f))
  (if (list? v) (filter string? v) '()))

;; The first requested skill name absent from the workspace library, or
;; #f when every name is known.
(define (unknown-skill-name names)
  (define known (for/list ([s (in-list (list-workspace-skills))]) (hash-ref s 'name)))
  (for/or ([n (in-list names)]) (and (not (member n known)) n)))

(define (delivery-action proc)
  (with-handlers ([exn:fail? (lambda (e)
                               (make-app-error unavailable (exn-message e) (hash)))])
    (define config (delivery-config))
    (unless config (error 'delivery "请在 Troupe 偏好目录配置 delivery.json"))
    (proc config (agents-now))))

(define troupe-operations
  (make-operation-table
   (list
    (make-operation "delivery.message"
                    (list (schema-parameter "conversation" String) (schema-parameter "text" String))
                    String (list unavailable)
                    #:description "Plan a delivery or confirm the current conversation's draft."
                    #:permission 'sensitive
                    #:handler (lambda (input)
                                (delivery-action
                                 (lambda (c ms)
                                   (delivery-message! c ms (hash-ref input "conversation")
                                                      (hash-ref input "text"))))))
    (make-operation "delivery.tick" '() (list-type String) (list unavailable)
                    #:description "Advance owner-approved delivery issues by one transition."
                    #:permission 'sensitive
                    #:handler (lambda (_) (delivery-action delivery-tick!)))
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
                          (schema-parameter "instructions" (optional-type String))
                          (schema-parameter "skills" (optional-type (list-type String))))
                    (reference-type "Agent")
                    (list invalid-argument no-such-skill)
                    #:description "Add an agent to the troupe and store it. The id is made from the name."
                    #:permission 'write
                    #:handler
                    (lambda (input)
                      (define name (string-trim (hash-ref input "name")))
                      (define skills (input-name-list input "skills"))
                      (define unknown (unknown-skill-name skills))
                      (cond
                        [(string=? name "")
                         (make-app-error invalid-argument "an agent needs a name" (hash "name" ""))]
                        [unknown
                         (make-app-error no-such-skill (format "no such skill ~a" unknown)
                                         (hash "skill" unknown))]
                        [else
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
                                     #f
                                     skills))))])))
    (make-operation "agents.update"
                    (list (schema-parameter "id" String)
                          (schema-parameter "name" (optional-type String))
                          (schema-parameter "engine" (optional-type String))
                          (schema-parameter "model" (optional-type String))
                          (schema-parameter "description" (optional-type String))
                          (schema-parameter "instructions" (optional-type String))
                          (schema-parameter "archived" (optional-type Bool))
                          (schema-parameter "skills" (optional-type (list-type String))))
                    (reference-type "Agent")
                    (list not-found invalid-argument no-such-skill)
                    #:description "Change the stored settings of an agent; a field left out keeps its value."
                    #:permission 'write
                    #:handler
                    (lambda (input)
                      (define m (find-any-agent (hash-ref input "id")))
                      (define given-name (hash-ref input "name" #f))
                      (define given-skills (hash-ref input "skills" #f))
                      (define skills (if (list? given-skills)
                                          (filter string? given-skills)
                                          (agent-skills m)))
                      (define unknown (and (list? given-skills) (unknown-skill-name skills)))
                      (cond [(not m)
                             (make-app-error not-found (format "no agent named ~a" (hash-ref input "id"))
                                             (hash "id" (hash-ref input "id")))]
                            [(and given-name (string=? (string-trim given-name) ""))
                             (make-app-error invalid-argument "an agent needs a name" (hash "id" (hash-ref input "id")))]
                            [unknown
                             (make-app-error no-such-skill (format "no such skill ~a" unknown)
                                             (hash "skill" unknown))]
                            [else
                             (agent-record
                              (agents-store!
                               (agent-change m
                                              #:name (or given-name (agent-name m))
                                              #:engine (hash-ref input "engine" (agent-engine m))
                                              #:model (hash-ref input "model" (agent-model m))
                                              #:description (hash-ref input "description" (agent-description m))
                                              #:instructions (hash-ref input "instructions" (agent-instructions m))
                                              #:archived (hash-ref input "archived" (agent-archived m))
                                              #:skills skills)))])))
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
    ;; Delete refuses an agent that has conversations: those whose first
    ;; message carries its id. Conversations kept before ids were stored
    ;; count for no agent, so they never hold one back.
    (make-operation "agents.delete"
                    (list (schema-parameter "id" String))
                    (reference-type "Status")
                    (list not-found invalid-argument)
                    #:description "Remove an agent for good, with its memory and skills. It must have no conversations: archive keeps those, delete does not. The built-in assistant stays. Answers the troupe as it stands."
                    #:permission 'write
                    #:handler
                    (lambda (input)
                      (define m (find-any-agent (hash-ref input "id")))
                      (define mine
                        (if m
                            (for/list ([e (in-list (history-entries))]
                                       #:when (equal? (hash-ref (history-summary (car e)) 'agent #f) (agent-id m)))
                              e)
                            '()))
                      (cond [(not m)
                             (make-app-error not-found (format "no agent named ~a" (hash-ref input "id"))
                                             (hash "id" (hash-ref input "id")))]
                            [(string=? (agent-id m) "assistant")
                             (make-app-error invalid-argument "the assistant stays" (hash "id" "assistant"))]
                            [(pair? mine)
                             (make-app-error invalid-argument "this agent has conversations; archive it instead"
                                             (hash "id" (agent-id m)))]
                            [else (agents-remove! (agent-id m)) (troupe-status)])))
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
                                                     #f #f (agent-instructions m) (agent-id m)
                                                     (agent-model m) (agent-skills m))])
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
    ;; Applications. The files in the conversation's directory are the
    ;; truth; a version is a copy kept when they change.
    (make-operation "apps.list" '() (list-type (reference-type "App"))
                    '()
                    #:description "Every application, newest change first: name, what it is for, the agent that owns it, status, and its versions."
                    #:permission 'read
                    #:handler (lambda (_input) (map application-value (apps-now))))
    (make-operation "apps.get"
                    (list (schema-parameter "id" String))
                    (reference-type "App")
                    (list not-found)
                    #:description "One application by id."
                    #:permission 'read
                    #:handler
                    (lambda (input)
                      (define a (find-app (hash-ref input "id")))
                      (if a (application-value a) (application-not-found (hash-ref input "id")))))
    (make-operation "apps.create"
                    (list (schema-parameter "name" String)
                          (schema-parameter "agent" String)
                          (schema-parameter "conversation" String)
                          (schema-parameter "description" (optional-type String))
                          (schema-parameter "icon" (optional-type String))
                          (schema-parameter "from" (optional-type String))
                          (schema-parameter "brief" (optional-type String)))
                    (reference-type "App")
                    (list invalid-argument not-found)
                    #:description "Make an application. Give exactly one of from (a directory you already wrote, relative to the conversation's working directory, with an index.html) or brief (what to build: the agent gets a turn in the conversation and builds it). The name must be new."
                    #:permission 'write
                    #:handler
                    (lambda (input)
                      (define agent-id (hash-ref input "agent"))
                      (define outcome
                        (and (find-agent agent-id)
                             (application-create! (hash-ref input "name") (hash-ref input "description" #f) (hash-ref input "icon" #f)
                                          agent-id (hash-ref input "conversation")
                                          (hash-ref input "from" #f) (hash-ref input "brief" #f))))
                      (cond [(not (find-agent agent-id))
                             (make-app-error not-found (format "no agent named ~a" agent-id) (hash "agent" agent-id))]
                            [(symbol? outcome)
                             (make-app-error invalid-argument
                                             (case outcome
                                               [(name-taken) "an application with this name already exists"]
                                               [(bad-source) "from must be a relative directory inside the conversation's working directory"]
                                               [(no-way) "give one of from or brief"]
                                               [(no-name) "an application needs a name"])
                                             (hash "name" (hash-ref input "name")))]
                            [else (application-value outcome)])))
    (make-operation "apps.update"
                    (list (schema-parameter "id" String)
                          (schema-parameter "name" (optional-type String))
                          (schema-parameter "description" (optional-type String))
                          (schema-parameter "icon" (optional-type String))
                          (schema-parameter "from" (optional-type String)))
                    (reference-type "App")
                    (list not-found invalid-argument)
                    #:description "Change an application's name, description or icon, or point it at a new directory (from); a field left out keeps its value. A new directory is kept as a new version."
                    #:permission 'write
                    #:handler
                    (lambda (input)
                      (define a (find-app (hash-ref input "id")))
                      (cond [(not a) (application-not-found (hash-ref input "id"))]
                            [else
                             (define outcome (application-update! a
                                                          #:name (hash-ref input "name" #f)
                                                          #:description (hash-ref input "description" #f)
                                                          #:icon (hash-ref input "icon" #f)
                                                          #:from (hash-ref input "from" #f)))
                             (if (symbol? outcome)
                                 (make-app-error invalid-argument
                                                 (if (eq? outcome 'name-taken) "an application with this name already exists"
                                                     "from must be a relative directory inside the conversation's working directory")
                                                 (hash "id" (hash-ref input "id")))
                                 (application-value (or (find-app (application-id a)) a)))])))
    (make-operation "apps.change"
                    (list (schema-parameter "id" String)
                          (schema-parameter "text" String))
                    (reference-type "App")
                    (list not-found)
                    #:description "Ask the owning agent to change an application. The turn starts at once; the application is building until it ends, and the files as they are then are kept as a new version. Read apps.get later for the result."
                    #:permission 'write
                    #:handler
                    (lambda (input)
                      (define a (find-app (hash-ref input "id")))
                      (if a
                          (application-value (application-change! a (hash-ref input "text")))
                          (application-not-found (hash-ref input "id")))))
    (make-operation "apps.retry"
                    (list (schema-parameter "id" String))
                    (reference-type "App")
                    (list not-found invalid-argument)
                    #:description "Re-run the build prompt for a failed or waiting application. Read apps.get later for the result."
                    #:permission 'write
                    #:handler
                    (lambda (input)
                      (define a (find-app (hash-ref input "id")))
                      (cond [(not a) (application-not-found (hash-ref input "id"))]
                            [else
                             (define outcome (application-retry! a))
                             (if (symbol? outcome)
                                 (make-app-error invalid-argument "the application is not in a retryable state" (hash "id" (hash-ref input "id")))
                                 (application-value (or (find-app (application-id a)) outcome)))])))
    (make-operation "apps.restore"
                    (list (schema-parameter "id" String)
                          (schema-parameter "version" Int64))
                    (reference-type "App")
                    (list not-found)
                    #:description "Put a kept version back as the application's files. The restored files are kept as the next version."
                    #:permission 'write
                    #:handler
                    (lambda (input)
                      (define a (find-app (hash-ref input "id")))
                      (define outcome (and a (application-restore! a (hash-ref input "version"))))
                      (cond [(not a) (application-not-found (hash-ref input "id"))]
                            [(eq? outcome 'not-found)
                             (make-app-error not-found (format "no version ~a" (hash-ref input "version")) (hash "version" (hash-ref input "version")))]
                            [else (application-value (or (find-app (application-id a)) a))])))
    (make-operation "apps.archive"
                    (list (schema-parameter "id" String)
                          (schema-parameter "archived" (optional-type Bool)))
                    (reference-type "App")
                    (list not-found)
                    #:description "Archive an application, or bring it back with archived=false. Its files and versions stay either way."
                    #:permission 'write
                    #:handler
                    (lambda (input)
                      (define a (find-app (hash-ref input "id")))
                      (if a
                          (application-value (application-set-archived! a (hash-ref input "archived" #t)))
                          (application-not-found (hash-ref input "id")))))
    ;; Pinning only changes where the app is shown: the sidebar lists
    ;; pinned apps in the order they were pinned.
    (make-operation "apps.pin"
                    (list (schema-parameter "id" String)
                          (schema-parameter "pinned" (optional-type Bool)))
                    (reference-type "App")
                    (list not-found)
                    #:description "Pin an application to the sidebar, or unpin it with pinned=false. Where it is shown is all that changes: an unpinned app still serves and is still listed on the Apps page."
                    #:permission 'write
                    #:handler
                    (lambda (input)
                      (define a (find-app (hash-ref input "id")))
                      (if a
                          (application-value (application-set-pinned! a (if (hash-ref input "pinned" #t) (current-seconds) #f)))
                          (application-not-found (hash-ref input "id")))))
    ;; call to one of them through the app's backend.
    (make-operation "apps.tools"
                    (list (schema-parameter "id" String))
                    (list-type (reference-type "AppTool"))
                    (list not-found)
                    #:description "The tools an application offers (from its troupe.json): name, description, inputSchema and the endpoint they reach. Each is called with apps.call."
                    #:permission 'read
                    #:handler
                    (lambda (input)
                      (define a (find-app (hash-ref input "id")))
                      (if a (hash-ref (application-value a) "tools") (application-not-found (hash-ref input "id")))))
    (make-operation "apps.call"
                    (list (schema-parameter "id" String)
                          (schema-parameter "tool" String)
                          (schema-parameter "arguments" (map-type Value))
                          (schema-parameter "card_id" (optional-type String))
                          (schema-parameter "session_id" (optional-type String)))
                    (reference-type "ToolResult")
                    (list not-found invalid-argument unavailable)
                    #:description "Call one of an application's tools through its backend. Arguments are checked against the tool's inputSchema first. The backend is started if it is not running; the answer is the text for the agent, with optional structuredContent and a card the page shows."
                    #:permission 'write
                    #:handler
                    (lambda (input)
                      (define a (find-app (hash-ref input "id")))
                      (cond [(not a) (application-not-found (hash-ref input "id"))]
                            [(application-archived a) (application-not-found (hash-ref input "id"))]
                            [else
                             (with-handlers ([exn:fail? (lambda (e)
                                                          (make-app-error unavailable (exn-message e)
                                                                          (hash "id" (hash-ref input "id") "tool" (hash-ref input "tool"))))])
                               (define arguments (hash-ref input "arguments" (hash)))
                               (call-app-tool! a (hash-ref input "tool") arguments
                                               (or (hash-ref input "card_id" #f) "")
                                               (or (hash-ref input "session_id" #f) "")))])))
    (make-operation "apps.backend"
                    (list (schema-parameter "id" String))
                    (reference-type "AppBackend")
                    (list not-found)
                    #:description "What an application's backend is doing: absent, stopped, starting, running or failed, with the port it answers on, the reason it failed and the last lines of its log."
                    #:permission 'read
                    #:handler
                    (lambda (input)
                      (define a (find-app (hash-ref input "id")))
                      (if a (hash-ref (application-value a) "backend") (application-not-found (hash-ref input "id")))))
    (make-operation "apps.backend.stop"
                    (list (schema-parameter "id" String))
                    (reference-type "AppBackend")
                    (list not-found)
                    #:description "Stop an application's backend. The next call to one of its tools starts it again."
                    #:permission 'write
                    #:handler
                    (lambda (input)
                      (define a (find-app (hash-ref input "id")))
                      (cond [(not a) (application-not-found (hash-ref input "id"))]
                            [else (backend-stop! (hash-ref input "id")) (hash-ref (application-value a) "backend")])))
                    ) troupe-schema))

