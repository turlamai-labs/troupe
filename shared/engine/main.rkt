#lang racket/base

;; Troupe desktop engine — the typed API surface (glaze.rktd
;; schema-module) over the operation table. The desktop routes and the
;; CLI end in the same handlers; this module only adds the session shell
;; (app meta, update check, shell appearance).

(require glaze
         glaze/api-macros
         glaze/types
         keel/error
         keel/operation
         json
         racket/file
         racket/port
         racket/string
         net/base64
         file/unzip
         (only-in racket/async-channel make-async-channel async-channel-put async-channel-get)
         (only-in web-server/http/request-structs header)
         (prefix-in core: "../../troupe/core/version.rkt")
         (prefix-in agents: "../../troupe/core/agents.rkt")
         (only-in "../../troupe/core/chat.rkt" chat-turn! chat-cancel! chat-answer! chat-running? chat-forget!
                  current-node-announce)
         (only-in "../../troupe/core/connectors.rkt" load-connectors save-connectors! connector-value)
         (only-in "../../troupe/core/artifacts.rkt" artifacts artifact-read)
         (prefix-in apps: "../../troupe/core/apps.rkt")
         (only-in "../../troupe/core/app-server.rkt" start-app-server! app-server-origin app-url
                                               current-agent-api-handler current-notify-handler)
         (only-in "../../troupe/core/app-callbacks.rkt" make-agent-api make-app-notify!)
         "../../troupe/core/schedules.rkt"
         (prefix-in settings: "../../troupe/core/settings.rkt")
         (prefix-in sys: glaze/sys/main)
         (only-in "../../troupe/core/history.rkt" history-append! history-entries history-summary history-load history-rename! history-delete! history-rewind! history-fork! history-archive! conversation-id?)
         (only-in "../../troupe/core/import.rkt" import-conversations!)
         (only-in "../../troupe/core/import-client.rkt" import-local!)
         (only-in "../../troupe/engines/status.rkt" engine-statuses)
         (only-in "../../troupe/engines/registry.rkt" engine-by-id)
         (only-in "../../troupe/engines/models.rkt" models-for-engine set-engine-model-extensions!)
         (only-in "../../troupe/engines/default-model.rkt" engine-default-model)
         (only-in "../../troupe/core/skills.rkt" list-workspace-skills read-workspace-skill
                  read-workspace-skill-record
                  create-workspace-skill! create-workspace-skill-entries!
                  rename-workspace-skill! update-workspace-skill-markdown!
                  delete-workspace-skill! exn:fail:skill? exn:fail:skill-code)
         (only-in "../../troupe/core/lark.rkt" lark-status lark-configure! lark-unbind! lark-reload!)
         "../../troupe/core/ops.rkt"
         "../../troupe/core/accounts.rkt"
         "../../troupe/core/account-id.rkt"
         (only-in "../../troupe/core/account-http.rkt" wrap-routes-for-accounts
                                               native-request? current-http-request
                                               read-only-response request-workspace-record)
         (only-in "../../troupe/core/node-server.rkt" node-routes node-engine-values install-node-hooks!)
         (only-in "../../troupe/core/platform-http.rkt" platform-routes)
         (only-in "../../troupe/core/entitlements.rkt" ensure-plans!)
         (only-in "../../troupe/core/platform.rkt" migrate-platform!)
         (only-in "../../troupe/core/client-config.rkt" client-config client-connected? client-node-status current-node
                                                  client-connect! client-disconnect! current-client-navigate)
         "../../troupe/core/delivery.rkt"
         glaze/browser
         "updater.rkt")

(provide start-delivery-worker!
         api
         troupe-app-id
         app-version
         troupe-agents
         apply-shell-appearance
         set-shell-appearance-setter!)

(define troupe-app-id "io.glaze.Troupe")
(define app-version core:app-version)

;; The agents the shell shows; archived ones stay in the file only. The
;; Core value has string keys; the wire value needs symbols so it is legal
;; JSON (the HTTP carrier validates that; the native bridge tolerated it).
(define (troupe-agents)
  (map string-keys->symbols (map agents:agent->app-value (agents:active-agents (agents-now)))))

;; The archived ones, for the page's archived list: kept with their
;; conversations, out of every working list.
(define (troupe-archived-agents)
  (map string-keys->symbols (map agents:agent->app-value (filter agents:agent-archived (agents-now)))))

;; The engine An agent thinks with; unknown ids fall back to the first agent.
(define (agent-engine-id id)
  (define all (agents-now))
  (define m (or (for/first ([m (in-list all)] #:when (equal? (agents:agent-id m) id)) m)
                (car all)))
  (agents:agent-engine m))

;; The agent's standing text, or empty for an unknown agent.
(define (agent-record-by-id id)
  (for/first ([m (in-list (agents-now))] #:when (equal? (agents:agent-id m) id)) m))

(define (agent-instructions id)
  (define m (agent-record-by-id id))
  (if m (agents:agent-instructions m) ""))

;; The agent's model and enabled skill names; an unknown id keeps the
;; engine default and an empty skill list.
(define (agent-model id)
  (define m (agent-record-by-id id))
  (if m (agents:agent-model m) "default"))

(define (agent-skill-names id)
  (define m (agent-record-by-id id))
  (if m (agents:agent-skills m) '()))

;; The current account may manage the workspace (owner or admin).
(define (current-workspace-admin?)
  (define ws (find-workspace (current-workspace-id)))
  (and ws (workspace-admin? (current-account) ws)))

;; #f when the current workspace accepts writes, otherwise the 403
;; workspace-expired response. Read routes do not call this.
(define (current-read-only)
  (read-only-response (request-workspace-record (current-http-request))))

;; An engine entry plus the model ids its agents can pick. Node proxies
;; report no model list here; the node's own engine choice applies.
(define (engine-with-models entry)
  (define id (hash-ref entry 'id ""))
  (define with-models
    (if (string-prefix? id "node:")
        (hash-set entry 'models '())
        (hash-set entry 'models (models-for-engine id))))
  ;; The local engine's own default model, read from its config; node
  ;; engines already carry `defaultModel` from the node record.
  (if (string-prefix? id "node:")
      with-models
      (let ([dm (engine-default-model id)])
        (if dm (hash-set with-models 'defaultModel dm) with-models))))

;; Map a skills library refusal to its HTTP status: a duplicate is a 409,
;; a missing skill a 404, every other refusal a 400 with its own code.
(define (skill-error-response e)
  (case (exn:fail:skill-code e)
    [(skill-exists) (error-response 409 (exn-message e) "skill-exists")]
    [(no-such-skill) (error-response 404 (exn-message e) "no-such-skill")]
    [(too-large too-many-files invalid-skill-payload)
     (error-response 400 (exn-message e) (symbol->string (exn:fail:skill-code e)))]
    [else (error-response 400 (exn-message e) "bad-skill-name")]))

;; ---------- notifications -----------------------------------------------------
;; A question from an engine is the one thing worth a desktop
;; notification. The owner can turn it off, and a quiet window holds it
;; back; the question still waits in the app.
;; Whether a notification should be held back by quiet hours. An important
;; event (a question, a waiting confirmation) is exempt unless the owner
;; turned the exemption off.
(define (quiet-suppressed? important?)
  (define d (seconds->date (current-seconds)))
  (define now (+ (* (date-hour d) 60) (date-minute d)))
  (define start (settings:hhmm->minutes (settings:setting-ref "notify.quietStart" "23:00")))
  (define end (settings:hhmm->minutes (settings:setting-ref "notify.quietEnd" "08:00")))
  (and (settings:setting-ref "notify.quiet" #f)
       (settings:minutes-in-window? now start end)
       (not (and important? (settings:setting-ref "notify.important" #t)))))

(define (notify-owner! agent-id title)
  (when (settings:setting-ref "notify.device" #t)
    (unless (quiet-suppressed? #t)
      (define m (for/first ([m (in-list (agents-now))] #:when (equal? (agents:agent-id m) agent-id)) m))
      (with-handlers ([exn:fail? void])
        (sys:notify! (format "Troupe · ~a" (if m (agents:agent-name m) agent-id))
                     (if (and (string? title) (> (string-length title) 0)) title "The agent waits for you"))))))

(define delivery-signal (make-semaphore 0))
(define (delivery-operation name input)
  (define result (call-operation troupe-operations name input))
  (if (call-result-ok? result)
      (call-result-value result)
      (error 'delivery "~a" (app-error-message (call-result-value result)))))

;; Start only on the machine explicitly designated by the owner. Polling
;; reconciles GitHub state. No turn runs just because a timer elapsed.
(define (worker-enabled?)
  (with-handlers ([exn:fail? (lambda (_) #f)])
    (define c (delivery-config))
    (and c (eq? #t (hash-ref c 'worker #f)))))

(define delivery-worker #f)
(define (start-delivery-worker!)
  (when (and (not delivery-worker) (worker-enabled?))
    (set! delivery-worker
       (thread
        (lambda ()
          (let loop ()
            (when (worker-enabled?)
              (with-handlers ([exn:fail? (lambda (_) (eprintf "Troupe delivery reconciliation blocked\n"))])
                (define messages (delivery-operation "delivery.tick" (hash)))
                (for ([m messages] #:unless (regexp-match? #rx"等待必需检查|等待主线检查" m))
                  (notify-owner! (hash-ref (delivery-config) 'inbox) m)))
              (sync/timeout 90 delivery-signal)
              (loop))))))))

(define (owner-delivery! conversation text send)
  (define answer
    (delivery-operation "delivery.message" (hash "conversation" conversation "text" text)))
  (history-append! conversation (hash 'type "user" 'text text))
  (history-append! conversation (hash 'type "agent" 'text answer 'stopReason "end_turn"))
  (when (and delivery-worker (equal? (string-trim text) "确认")) (semaphore-post delivery-signal))
  (send 'chunk (hasheq 'text answer))
  (hasheq 'stopReason "end_turn"))

;; ---------- schedules ------------------------------------------------------
;; One runner for the whole app. A due schedule runs one turn in a
;; conversation of its own through the same chat path the page uses;
;; the reply lands in the history and the sidebar picks it up.
(define schedule-run!
  (make-parameter (lambda (agent conversation prompt s)
                    (define a (and (non-empty-string? (schedule-app s)) (apps:find-app (schedule-app s))))
                    (if a
                        ;; A schedule that names an app: its owner changes the
                        ;; app (a new version), the text is the change request.
                        (apps:application-change! a prompt)
                        (chat-turn! (agent-engine-id agent) conversation prompt void #f #f
                                    (agent-instructions agent) agent
                                    (agent-model agent) (agent-skill-names agent))))))

;; The installation's files live per account (accounts/<id>/); a layout from before accounts is moved into the default account first, before anything reads a file. Workspaces without a plan pick up the internal default at the same time.
(void (migrate-legacy-layout!))
(void (ensure-plans!))
(void (migrate-platform!))

;; One runner and one list per account and workspace, started the first
;; time the account's schedules are read or saved; the runner's thread
;; keeps that account's file set.
(define schedule-boxes (make-hash))
(define (schedule-box account ws)
  (define key (cons account ws))
  (hash-ref! schedule-boxes key
             (lambda () (with-workspace account ws
                          (lambda ()
                            (start-scheduler! (lambda (m c p s) ((schedule-run!) m c p s))))))))
(define schedules-box (schedule-box default-account default-workspace-id))

;; ---------- Lark channel ------------------------------------------------
;; One long connection for the whole app, brought up from the stored
;; settings at start and restarted whenever the Channels page saves.
;; The module body's bare calls are wrapped in void: `raco exe` prints
;; every non-void top-level result, and a packaged GUI app that prints
;; opens a console window (see main.rkt).
(void (lark-reload!))

;; Engine nodes: remote engines registered by desktop apps reach this
;; server over the node routes; the chat layer claims their engine ids
;; through the hooks installed here.
(void (install-node-hooks!))

;; A build that was running when the server stopped has no live turn any
;; more: reconcile every account's interrupted build to failed on boot
;; instead of hanging at 制作中.
(void (apps:apps-reconcile-all!))

;; The custodian turns run under. A page's connection owns only the
;; relay of events, so a page that goes away mid-turn (a phone browser
;; on a slow network, a long silence from the engine) does not take the
;; turn down: it finishes and the reply lands in the conversation.
(define turn-custodian (current-custodian))

;; Idle gap between SSE keepalive comments on the chat stream, well under
;; the web-server's 60 s response-send timeout.
(define chat-stream-keepalive-secs 15)

;; ---------- application pages -------------------------------------------
;; One loopback server for the whole app: every application's page is
;; served from it, so the page and its backend share an origin and the
;; page's own `fetch("api/…")` reaches the backend. Bound to the
;; loopback interface only; the Host check in app-server keeps a page
;; on the network from reading an app through it.
(void (start-app-server!))

;; What a running app may ask: the agents it can address, one question
;; answered by an agent in a conversation of the app's own, and a way
;; to tell the person. The same chat path the page uses.
(void
 (current-agent-api-handler
  (make-agent-api
   (lambda (agent conversation prompt)
     (chat-turn! (agent-engine-id agent) conversation prompt void #f #f
                  (agent-instructions agent) agent
                  (agent-model agent) (agent-skill-names agent)))
   (lambda ()
     (map (lambda (m) (hash 'id (agents:agent-id m) 'name (agents:agent-name m) 'description (agents:agent-description m)))
          (agents:active-agents (agents-now))))))
 (current-notify-handler
  (make-app-notify!
   (lambda (title body quiet)
     (when (settings:setting-ref "notify.device" #t)
       (unless (or quiet (quiet-suppressed? #f))
         (with-handlers ([exn:fail? void]) (sys:notify! title body))))))))

;; ---------- shell appearance ------------------------------------------
;; The page's theme choice reaches the native title bar through this
;; setter so the two never disagree (design-standard §11).

(define shell-appearance-setter (make-parameter void))

(define (set-shell-appearance-setter! setter)
  (shell-appearance-setter setter))

(define (apply-shell-appearance mode)
  (define normalized
    (cond [(ormap (lambda (m) (equal? m mode)) '("system" "light" "dark")) mode]
          [else #f]))
  (if normalized
      (begin ((shell-appearance-setter) normalized)
             (hasheq 'ok #t 'mode normalized))
      (hasheq 'ok #f 'error "unknown mode" 'mode mode)))

;; ---------- routes -----------------------------------------------------

;; An application result for the page: the application, or the code of
;; the reason it was refused (name-taken, bad-source, no-way, not-found).
;; The Core hands out string keys (the MCP and CLI shape); the bridge
;; wants symbol keys at every level.
(define (string-keys->symbols v)
  (cond [(hash? v) (for/hasheq ([(k x) (in-hash v)])
                     (values (if (string? k) (string->symbol k) k) (string-keys->symbols x)))]
        [(list? v) (map string-keys->symbols v)]
        [else v]))

(define (app-outcome a)
  (if (symbol? a)
      (hasheq 'ok #f 'error (symbol->string a))
      (hasheq 'ok #t 'application (live-app-value a))))

;; An application with the loopback URL its page loads from.
(define (live-app-value a)
  (define v (apps:application->value a))
  (string-keys->symbols
   (if (app-server-origin)
       (hash-set v "url" (app-url (apps:application-id a)))
       v)))

;; An operation's result in the page's shape: the value under its
;; operation's key, or the code and the reason it was refused.
(define (op-result name input)
  (define result (call-operation troupe-operations name input))
  (if (call-result-ok? result)
      (hasheq 'ok #t 'result (string-keys->symbols (call-result-value result)))
      (hasheq 'ok #f
              'error (app-error-code (call-result-value result))
              'message (app-error-message (call-result-value result)))))

(define-api-routes api-routes
  [(GET "api/health" #:returns (grecord "Health" "ok" GBool
                                        "version" GString))
   (health)
   (hasheq 'ok #t 'version app-version)]

  [(POST "api/app/meta" #:returns GValue)
   (app-meta)
   ;; local: the page runs in the desktop window, which is the owner
   ;; of this computer and never signs in.
   (hasheq 'name "Troupe" 'version app-version
           'local (and (native-request? (current-http-request)) #t))]

  ;; The cloud service from the local app: this computer as an engine
  ;; node of a troupe-server, and the window showing that server's page.
  [(POST "api/client/status" #:returns GValue)
   (client-status)
   (define cfg (client-config))
   (hasheq 'ok #t
           'connected (and (client-connected?) (current-node) #t)
           'server (and cfg (hash-ref cfg 'server ""))
           'account (and cfg (hash-ref cfg 'name ""))
           'device (and cfg (hash-ref cfg 'device ""))
           'node (client-node-status))]

  [(POST "api/client/connect" #:returns GValue)
   (client-connect [server GString] [name GString] [password GString] [device GString])
   (with-handlers ([exn:fail? (lambda (e) (error-response 401 (exn-message e) "bad-credentials"))])
     (client-connect! server name password device)
     (hasheq 'ok #t))]

  [(POST "api/client/open" #:returns GValue)
   (client-open)
   (define nav (current-client-navigate))
   (define cfg (client-config))
   (if (and nav cfg) (begin (nav (hash-ref cfg 'server "")) (hasheq 'ok #t)) (hasheq 'ok #f))]

  [(POST "api/client/disconnect" #:returns GValue)
   (client-disconnect)
   (client-disconnect!)
   (hasheq 'ok #t)]

  [(POST "api/agents" #:returns GValue)
   (agents)
   (hasheq 'ok #t 'agents (troupe-agents) 'archived (troupe-archived-agents))]

  ;; What the engine page shows: whether each engine can start here and
  ;; the version it reports.
  [(POST "api/engines" #:returns GValue)
   (engines)
   (hasheq 'ok #t 'engines (map engine-with-models (append (engine-statuses) (node-engine-values (current-account)))))]

  ;; The workspace skills library: shared markdown instructions any agent
  ;; can enable. Managing it is a workspace admin action; reading it is
  ;; open to members.
  [(GET "api/skills" #:returns GValue)
   (skills)
   (hasheq 'ok #t 'skills (list-workspace-skills))]

  [(POST "api/skills" #:returns GValue)
   (skills-create [name GString] [markdown GString])
   (define gate0 (current-read-only))
   (if gate0 gate0
       (begin
         (unless (current-workspace-admin?) (error-response 403 "workspace admin only" "forbidden"))
         (with-handlers ([exn:fail:skill? skill-error-response])
           (define skill (create-workspace-skill! name markdown))
           (hasheq 'ok #t 'skill skill))))]

  ;; One skill's full record: markdown plus every file with its size.
  [(GET "api/skills/:name" #:returns GValue)
   (skills-detail name)
   (with-handlers ([exn:fail:skill? skill-error-response])
     (define skill (read-workspace-skill-record name))
     (if skill
         (hasheq 'ok #t 'skill skill)
         (error-response 404 "no such skill" "no-such-skill")))]

  ;; Multi-file upload without an archive: {name?, files:[{path, content}]}
  ;; or binary entries {path, base64, binary: true}.
  [(POST "api/skills/files" #:returns GValue)
   (skills-import-files [name GString ""] [files GValue])
   (unless (current-workspace-admin?) (error-response 403 "workspace admin only" "forbidden"))
   (with-handlers ([exn:fail:skill? skill-error-response])
     (define entries (map skill-entry-bytes (body-list files 'files)))
     (define skill (create-workspace-skill-entries! (and (non-empty-string? name) name) entries))
     (hasheq 'ok #t 'skill skill))]

  ;; Archive upload: {name?, zip} where zip is a base64-encoded .zip.
  [(POST "api/skills/upload" #:returns GValue)
   (skills-upload [name GString ""] [zip GString ""])
   (unless (current-workspace-admin?) (error-response 403 "workspace admin only" "forbidden"))
   (with-handlers ([exn:fail:skill? skill-error-response]
                   [exn:fail? (lambda (_) (error-response 400 "could not read the zip" "invalid-skill-payload"))])
     (define raw (base64-decode (string->bytes/utf-8 (without-data-url zip))))
     (define entries (unzip-skill-bytes raw))
     (define skill (create-workspace-skill-entries! (and (non-empty-string? name) name) entries))
     (hasheq 'ok #t 'skill skill))]

  [(POST "api/skills/rename" #:returns GValue)
   (skills-rename [name GString] [to GString])
   (unless (current-workspace-admin?) (error-response 403 "workspace admin only" "forbidden"))
   (with-handlers ([exn:fail:skill? skill-error-response])
     (define skill (rename-workspace-skill! name to))
     (hasheq 'ok #t 'skill skill))]

  [(PUT "api/skills/:name/markdown" #:returns GValue)
   (skills-markdown name [markdown GString])
   (unless (current-workspace-admin?) (error-response 403 "workspace admin only" "forbidden"))
   (with-handlers ([exn:fail:skill? skill-error-response])
     (define skill (update-workspace-skill-markdown! name markdown))
     (hasheq 'ok #t 'skill skill))]

  [(DELETE "api/skills/:name" #:returns GValue)
   (skills-delete name)
   (define gate1 (current-read-only))
   (if gate1 gate1
       (begin
         (unless (current-workspace-admin?) (error-response 403 "workspace admin only" "forbidden"))
         (with-handlers ([exn:fail:skill? skill-error-response])
           (delete-workspace-skill! name)
           (hasheq 'ok #t))))]

  ;; Workspace-added model ids for one base engine; replacing the list is
  ;; a workspace admin action.
  [(PUT "api/engines/:id/models" #:returns GValue)
   (engines-models id [models GValue])
   (unless (current-workspace-admin?) (error-response 403 "workspace admin only" "forbidden"))
   (unless (engine-by-id id) (error-response 404 "no such engine" "not-found"))
   (define clean (filter string? (body-list models 'models)))
   (set-engine-model-extensions! id clean)
   (hasheq 'ok #t 'engine id 'models (models-for-engine id))]

  ;; MCP servers the owner registered; a new engine session gets them all.
  [(POST "api/connectors" #:returns GValue)
   (connectors)
   (hasheq 'ok #t 'connectors (map connector-value (load-connectors)))]

  [(POST "api/connectors/save" #:returns GValue)
   (connectors-save [connectors GValue])
   (hasheq 'ok #t 'connectors (map connector-value (save-connectors! (body-list connectors 'connectors "connectors"))))]

  ;; One agent at a time: create, change settings, archive. These call
  ;; the same operations the CLI and the MCP server call, so two surfaces
  ;; editing different agents never overwrite each other.
  [(POST "api/agents/create" #:returns GValue)
   (agents-create [fields GValue])
   (define gate-a (current-read-only))
   (if gate-a gate-a (agent-result (call-operation troupe-operations "agents.create" (create-fields fields))))]

  [(POST "api/agents/update" #:returns GValue)
   (agents-update [fields GValue])
   (define gate-b (current-read-only))
   (if gate-b gate-b (agent-result (call-operation troupe-operations "agents.update" (body-map fields))))]

  [(POST "api/agents/archive" #:returns GValue)
   (agents-archive [id GString])
   (define gate-c (current-read-only))
   (if gate-c gate-c (agent-result (call-operation troupe-operations "agents.archive" (hash "id" id))))]

  [(POST "api/agents/delete" #:returns GValue)
   (agents-delete [id GString])
   (define gate-d (current-read-only))
   (if gate-d gate-d (agent-result (call-operation troupe-operations "agents.delete" (hash "id" id))))]

  [(POST "api/app/set-appearance" #:returns GValue)
   (app-set-appearance [mode GString "system"])
   (apply-shell-appearance mode)]

  [(POST "api/app/update-check" #:returns GValue)
   (app-update-check)
   ;; Family notify-and-open semantics: a failed check degrades to "up
   ;; to date", never to a less-verified claim.
   (let ([candidate (check-update-signed app-version)])
     (if candidate
         (hasheq 'ok #t 'update-available #t
                 'version (hash-ref candidate 'version)
                 'url (hash-ref candidate 'url))
         (hasheq 'ok #t 'update-available #f)))]

  ;; Notify-and-open: the release page opens in the system browser. The
  ;; page can make the shell open a browser, so only the project's own
  ;; release pages pass.
  [(POST "api/app/open-url" #:returns GValue)
   (app-open-url [url GString])
   (unless (regexp-match? #px"^https://github\\.com/turlamai-labs/troupe/" url)
     (error 'open-url "only Troupe release pages open in a browser"))
   (open-browser url)
   (hasheq 'ok #t)]

  ;; One turn, streamed: "chunk" carries a piece of the reply as it
  ;; arrives, "done" ends the turn, "error" ends it without a reply.
  [(POST "api/chat" #:returns GValue)
   (chat [agent GString] [conversation GString] [text GString])
   (define gate-chat (current-read-only))
   (define events (make-async-channel))
   (define snapshot (account-snapshot (current-account) (current-workspace-id)))
   ;; The turn runs under the server's custodian and reports through the
   ;; channel; the connection only relays. When the page goes away the
   ;; relay ends and the turn still finishes and is recorded.
   (unless gate-chat
   (parameterize ([current-custodian turn-custodian])
     (thread
      (lambda ()
        (restore-snapshot snapshot
          (lambda ()
            (define (emit name data) (async-channel-put events (cons name data)))
            (parameterize ([current-node-announce
                            (lambda (desc)
                              (emit 'node
                                    (hasheq 'id (hash-ref desc 'id)
                                            'name (hash-ref desc 'name)
                                            'engine (hash-ref desc 'engine))))])
              (with-handlers ([exn:fail? (lambda (e) (emit 'error (hasheq 'message (exn-message e))))])
              (define (plain)
                (chat-turn! (agent-engine-id agent) conversation text
                            (lambda (piece) (emit 'chunk (hasheq 'text piece)))
                            (lambda (question) (notify-owner! agent (hash-ref question 'title "")) (emit 'question question))
                            (lambda (tool) (emit 'tool tool)) (agent-instructions agent) agent
                            (agent-model agent) (agent-skill-names agent)))
              ;; A delivery member turns a message into a delivery draft. A message
              ;; that is not a delivery (a question, a remark) is answered as an
              ;; ordinary turn instead of failing.
              (define (delivery)
                (with-handlers ([exn:fail?
                                 (lambda (e)
                                   (if (regexp-match? #rx"缺少任务或验收标准" (exn-message e))
                                       (plain)
                                       (raise e)))])
                  (owner-delivery! conversation text
                                   (lambda (name data) (emit name data)))))
              (define result
                (if (delivery-member? agent) (delivery) (plain)))
              (emit 'done (hasheq 'stopReason (hash-ref result 'stopReason "end_turn"))))))))))
   )
   (if gate-chat gate-chat
   (streaming-response
    (lambda (out)
      (define (send name data)
        (fprintf out "event: ~a\ndata: ~a\n\n" name (jsexpr->string data))
        (flush-output out))
      ;; The web-server kills a connection idle for its response-send
      ;; timeout (60 s default). A long silent turn would drop the browser
      ;; stream mid-turn; a comment frame on an idle timer writes something,
      ;; resetting the lease. This route alone keeps the timer alive; other
      ;; routes keep the server default.
      (define (keepalive)
        (fprintf out ": keepalive\n\n")
        (flush-output out))
      (let relay ()
        (define e (sync/timeout chat-stream-keepalive-secs events))
        (cond
          [(not e)
           (with-handlers ([exn:fail? void]) (keepalive))
           (relay)]
          [else
           ;; A page that already left: stop relaying, the turn goes on.
           (with-handlers ([exn:fail? void]) (send (car e) (cdr e)))
           (unless (member (car e) '(done error)) (relay))])))
    #:mime #"text/event-stream"
    #:headers (list (header #"Cache-Control" #"no-cache"))))]

  [(POST "api/chat/cancel" #:returns GValue)
   (chat-cancel [conversation GString])
   (hasheq 'ok #t 'cancelled (and (chat-cancel! conversation) #t))]

  [(POST "api/chat/answer" #:returns GValue)
   (chat-answer [conversation GString] [optionId GString])
   (hasheq 'ok #t 'answered (and (chat-answer! conversation optionId) #t))]

  ;; Every stored conversation for the sidebar, newest first. Each one
  ;; carries the agent that owns it: the agent that answered its first
  ;; message, else the first agent on the engine that did (conversations
  ;; kept before agents were recorded).
  [(POST "api/conversations" #:returns GValue)
   (conversations)
   (hasheq 'ok #t
           'conversations (for/list ([e (in-list (history-entries))])
                            (define s (history-summary (car e)))
                            (define owner (or (hash-ref s 'agent #f)
                                              (for/or ([m (in-list (troupe-agents))]
                                                       #:when (equal? (hash-ref m 'engine) (hash-ref s 'engine)))
                                                (hash-ref m 'id))))
                            (hash-set* s 'at (cdr e) 'agent (or owner "assistant"))))]

  ;; The events of one stored conversation, oldest first, as written.
  [(POST "api/history" #:returns GValue)
   (history [conversation GString])
   (hasheq 'ok #t 'events (history-load conversation))]

  ;; The owner names or removes a conversation.
  [(POST "api/conversations/rename" #:returns GValue)
   (conversations-rename [conversation GString] [title GString])
   (if (not (conversation-id? conversation))
       (error-response 400 "bad conversation id" "invalid-args")
       (hasheq 'ok #t 'title (history-rename! conversation title)))]

  ;; Deleting is for good: the record and the engine's working files go
  ;; with it. The page asks first.
  [(POST "api/conversations/delete" #:returns GValue)
   (conversations-delete [conversation GString])
   (if (not (conversation-id? conversation))
       (error-response 400 "bad conversation id" "invalid-args")
       (hasheq 'ok #t 'deleted (history-delete! conversation)))]

  ;; Archive takes a conversation out of the lists and keeps it; restore
  ;; brings it back. Nothing moves on disk but a marker.
  [(POST "api/conversations/archive" #:returns GValue)
   (conversations-archive [conversation GString] [archived GBool])
   (if (not (conversation-id? conversation))
       (error-response 400 "bad conversation id" "invalid-args")
       (hasheq 'ok #t 'archived (history-archive! conversation archived)))]

  ;; Conversation control. Rewind takes the conversation back to its
  ;; first `keep` events: the engine's session is dropped, and the next
  ;; turn opens a new one told the record that remains. Fork starts a
  ;; second conversation from that point. Neither is allowed while a
  ;; turn is running.
  [(POST "api/conversations/rewind" #:returns GValue)
   (conversations-rewind [conversation GString] [keep GInt64])
   (if (chat-running? conversation)
       (hasheq 'ok #f 'reason "running")
       (begin (chat-forget! conversation)
              (hasheq 'ok #t 'kept (history-rewind! conversation keep))))]

  [(POST "api/conversations/fork" #:returns GValue)
   (conversations-fork [conversation GString] [keep GInt64])
   (hasheq 'ok #t 'conversation (history-fork! conversation keep))]

  ;; Conversations another installation sent over the API. The request
  ;; runs under the signed-in account; conversations the account already
  ;; has are skipped, the rest are appended in order. One batch over the
  ;; entry limit is refused wholesale, so nothing partial lands.
  [(POST "api/import/conversations" #:returns GValue)
   (import-conversations [conversations GValue])
   (define list (body-list conversations 'conversations "conversations"))
   (define total-entries
     (for/sum ([c (in-list list)])
       (length (body-list (and (hash? c) (hash-ref c 'history (lambda () (hash-ref c "history" #f))))
                           'history "history"))))
   (if (> total-entries 2000)
       (error-response 400 "batch too large" "too-large")
       (let ([result (import-conversations! list)])
         (hasheq 'ok #t
                 'imported (hash-ref result 'imported 0)
                 'skipped (hash-ref result 'skipped '()))))]

  ;; The desktop shell copies this computer's conversations to the server
  ;; it signed in to. The saved connection lives in client.json under the
  ;; installation root; no saved connection means 409 not-connected.
  [(POST "api/import/local" #:returns GValue)
   (import-local)
   (define connection (read-cloud-connection))
   (if (not connection)
       (error-response 409 "no saved server connection" "not-connected")
       (with-handlers ([exn:fail? (lambda (e) (hasheq 'ok #f 'error (exn-message e)))])
         (let ([result (import-local! #:server (hash-ref connection "server")
                                       #:token (hash-ref connection "token"))])
           (hasheq 'ok #t
                   'imported (hash-ref result 'imported 0)
                   'skipped (hash-ref result 'skipped '())))))]

  ;; Files engines left in conversation directories, and one of them
  ;; for the preview.
  [(POST "api/apps" #:returns GValue)
   (apps)
   ;; Archived applications ride along so the page can list them for restoring.
   (hasheq 'ok #t 'artifacts (artifacts) 'applications (map live-app-value (apps-now))
          'archived (map live-app-value (filter apps:application-archived (apps:apps-all))))]

  [(POST "api/apps/file" #:returns GValue)
   (apps-file [conversation GString] [name GString])
   (define file (with-handlers ([exn:fail? (lambda (_) #f)]) (artifact-read conversation name)))
   (if file (hasheq 'ok #t 'file file) (hasheq 'ok #f))]

  ;; Applications: the record, built from a directory the agent wrote
  ;; or from a brief the owning agent builds in a turn of its own.
  [(POST "api/apps/create" #:returns GValue)
   (apps-create [name GString] [description GString] [icon GString] [agent GString]
                [conversation GString] [from GString] [brief GString])
   ;; An application built from the Apps page gets a conversation of
   ;; its own, named after it, so its build and changes are one thread
   ;; in the sidebar.
   (define conv
     (if (string=? (string-trim conversation) "")
         (format "app~a" (number->string (inexact->exact (floor (current-inexact-milliseconds))) 16))
         conversation))
   (define outcome
     (apps:application-create! name description icon agent conv
                               (if (string=? from "") #f from)
                               (if (string=? brief "") #f brief)))
   (when (and (apps:application? outcome) (string=? (string-trim conversation) ""))
     (with-handlers ([exn:fail? void]) (history-rename! conv (format "App: ~a" (apps:application-name outcome)))))
   (app-outcome outcome)]

  [(POST "api/apps/open" #:returns GValue)
   (apps-open [id GString] [version GString])
   (define a (apps:find-app id))
   (define v (string->number version))
   (define file (and a (with-handlers ([exn:fail? (lambda (_) #f)]) (apps:application-read a (and v (exact-positive-integer? v) v)))))
   (if file (hasheq 'ok #t 'file file) (hasheq 'ok #f))]

  [(POST "api/apps/change" #:returns GValue)
   (apps-change [id GString] [text GString])
   (define a (apps:find-app id))
   (if a (app-outcome (apps:application-change! a text)) (hasheq 'ok #f 'error "not-found"))]

  [(POST "api/apps/retry" #:returns GValue)
   (apps-retry [id GString])
   (define a (apps:find-app id))
   (if a (app-outcome (apps:application-retry! a)) (hasheq 'ok #f 'error "not-found"))]

  [(POST "api/apps/update" #:returns GValue)
   (apps-update [id GString] [name GString] [description GString] [icon GString] [from GString])
   (define a (apps:find-app id))
   (if a
       (app-outcome (apps:application-update! a
                                             #:name (if (string=? name "") #f name)
                                             #:description (if (string=? description "") #f description)
                                             #:icon (if (string=? icon "") #f icon)
                                             #:from (if (string=? from "") #f from)))
       (hasheq 'ok #f 'error "not-found"))]

  [(POST "api/apps/restore" #:returns GValue)
   (apps-restore [id GString] [version GString])
   (define a (apps:find-app id))
   (define v (string->number version))
   (if (and a v)
       (app-outcome (apps:application-restore! a v))
       (hasheq 'ok #f 'error "not-found"))]

  [(POST "api/apps/archive" #:returns GValue)
   (apps-archive [id GString])
   (define a (apps:find-app id))
   (if a (app-outcome (apps:application-set-archived! a #t)) (hasheq 'ok #f 'error "not-found"))]

  ;; Undoing an archive, and pinning an app to the sidebar.
  [(POST "api/apps/unarchive" #:returns GValue)
   (apps-unarchive [id GString])
   (define a (apps:find-app id))
   (if a (app-outcome (apps:application-set-archived! a #f)) (hasheq 'ok #f 'error "not-found"))]

  [(POST "api/apps/pin" #:returns GValue)
   (apps-pin [id GString] [pinned GBool])
   (define a (apps:find-app id))
   (if a (app-outcome (apps:application-set-pinned! a (if pinned (current-seconds) #f))) (hasheq 'ok #f 'error "not-found"))]

  ;; What an app's manifest offers and the state of its backend, both
  ;; read live; the same operations the MCP server exposes, so a tool
  ;; list the agent sees and the one the page shows cannot disagree.
  [(POST "api/apps/tools" #:returns GValue)
   (apps-tools [id GString])
   (op-result "apps.tools" (hash "id" id))]

  [(POST "api/apps/backend" #:returns GValue)
   (apps-backend [id GString])
   (op-result "apps.backend" (hash "id" id))]

  [(POST "api/apps/backend/stop" #:returns GValue)
   (apps-backend-stop [id GString])
   (op-result "apps.backend.stop" (hash "id" id))]

  [(POST "api/apps/call" #:returns GValue)
   (apps-call [id GString] [tool GString] [arguments GValue])
   (op-result "apps.call" (hash "id" id "tool" tool "arguments" (if (hash? arguments) (body-map arguments) (hash))))]

  ;; Schedules: the list the runner works from, replaced whole on save.
  ;; A kept id keeps its last run so saving does not re-run today's turn.
  [(POST "api/schedules" #:returns GValue)
   (schedules)
   (hasheq 'ok #t 'schedules (map schedule-value (unbox (schedule-box (current-account) (current-workspace-id)))))]

  [(POST "api/schedules/save" #:returns GValue)
   (schedules-save [schedules GValue])
   (define old (unbox (schedule-box (current-account) (current-workspace-id))))
   (define saved
     (for/list ([v (in-list (body-list schedules 'schedules "schedules"))])
       (define s (schedule-from-value v))
       (define prev (for/first ([o (in-list old)] #:when (equal? (schedule-id o) (schedule-id s))) o))
       (if prev (struct-copy schedule s [last (schedule-last prev)] [last-state (schedule-last-state prev)]) s)))
   (set-box! (schedule-box (current-account) (current-workspace-id)) saved)
   (save-schedules! saved)
   (hasheq 'ok #t 'schedules (map schedule-value saved))]

  ;; Owner preferences the Core reads (notifications and their quiet
  ;; hours); one key at a time.
  [(POST "api/settings" #:returns GValue)
   (settings)
   ;; Symbol-keyed hash: jsexpr? accepts symbol keys, and jsexpr->string
   ;; writes them as JSON strings. A string-keyed hash fails the GValue
   ;; schema, which answered "internal error" on load and save.
   (hasheq 'ok #t 'settings (settings:settings))]

  [(POST "api/settings/save" #:returns GValue)
   (settings-save [key GString] [value GValue])
   (define gate-set (current-read-only))
   (if gate-set gate-set
       (begin
         (settings:setting-set! key value)
         (hasheq 'ok #t 'settings (settings:settings))))]

  ;; The Lark channel: whether the long connection is up, who is bound
  ;; as the owner and which agent answers. The secret is never returned.
  [(POST "api/lark" #:returns GValue)
   (lark)
   (hasheq 'ok #t 'lark (lark-status))]

  [(POST "api/lark/save" #:returns GValue)
   (lark-save [appId GString] [appSecret GString] [agent GString] [enabled GBool])
   ;; An empty secret keeps the stored one, so the page can show the
   ;; form without the secret.
   (define secret (if (string=? (string-trim appSecret) "")
                      (settings:setting-ref "lark.appSecret" "")
                      appSecret))
   (lark-configure! appId secret agent enabled)
   (hasheq 'ok #t 'lark (lark-status))]

  [(POST "api/lark/unbind" #:returns GValue)
   (lark-unbind)
   (hasheq 'ok #t 'lark (lark-unbind!))])

;; An object from the page with every key spelled as a string, which is
;; what the operation table's handlers read.
(define (body-map v)
  (if (hash? v)
      (for/hash ([(k value) (in-hash v)])
        (values (if (symbol? k) (symbol->string k) k) value))
      (hash)))

;; Engine for a new agent when the request does not name one: copy the
;; account's default node ("auto" or a node id) over the base engine.
(define (default-agent-engine)
  (define node (account-default-node (current-account)))
  (if (equal? node "auto")
      (format "node:auto:~a" agents:default-engine)
      (format "node:~a:~a" node agents:default-engine)))

(define (create-fields fields)
  (define mapped (body-map fields))
  (if (non-empty-string? (or (hash-ref mapped "engine" #f) ""))
      mapped
      (hash-set mapped "engine" (default-agent-engine))))

;; An agent operation's result for the page: the agent and the roster
;; it now shows, or the error code and message.
(define (agent-result result)
  (if (call-result-ok? result)
      (hasheq 'ok #t 'agent (string-keys->symbols (call-result-value result)) 'agents (troupe-agents)
              'archived (troupe-archived-agents))
      (hasheq 'ok #f
              'error (app-error-code (call-result-value result))
              'message (app-error-message (call-result-value result))
              'agents (troupe-agents)
              'archived (troupe-archived-agents))))

;; The page posts {key: [...]}; GValue may hand the object over with
;; symbol or string keys, so both spellings are accepted. A bare list is
;; taken as is.
(define (body-list v . keys)  (cond [(list? v) v]
        [(hash? v)
         (or (for/first ([k (in-list keys)] #:when (hash-has-key? v k))
               (define l (hash-ref v k))
               (and (list? l) l))
             '())]
        [else '()]))

;; A file entry from the page: either UTF-8 text under `content`, or a
;; binary file as base64 under `base64` with `binary` set.
(define (skill-entry-bytes f)
  (define m (body-map f))
  (define path (or (hash-ref m "path" "") ""))
  (define bytes
    (if (hash-ref m "binary" #f)
        (base64-decode (string->bytes/utf-8 (or (hash-ref m "base64" "") "")))
        (string->bytes/utf-8 (or (hash-ref m "content" "") ""))))
  (hasheq 'path path 'bytes bytes))

;; Drop a `data:...;base64,` prefix the browser may add to a reading.
(define (without-data-url s)
  (cond
    [(not (string-prefix? s "data:")) s]
    [(regexp-match-positions #rx"," s) => (lambda (m) (substring s (add1 (cdar m))))]
    [else s]))

;; Read every non-directory entry out of an in-memory zip archive.
(define (unzip-skill-bytes raw)
  (define in (open-input-bytes raw))
  (define zipdir (read-zip-directory in))
  (define entries '())
  (for ([name-b (in-list (zip-directory-entries zipdir))])
    (unzip-entry in zipdir name-b
      (lambda (name dir? port)
        (unless dir?
          (set! entries (cons (hasheq 'path (bytes->string/latin-1 name)
                                      'bytes (port->bytes port))
                              entries))))))
  (reverse entries))

;; The saved cloud connection: client.json in the installation root,
;; written by the sign-in flow on the Devices page. Answers the parsed
;; hash, or #f when there is no usable server and token.
(define (read-cloud-connection)
  (define file (build-path (troupe-root) "client.json"))
  (and (file-exists? file)
       (with-handlers ([exn:fail? (lambda (_) #f)])
         (define j (string->jsexpr (file->string file)))
         (define (get k) (hash-ref j k (lambda () (hash-ref j (symbol->string k) #f))))
         (and (hash? j)
              (non-empty-string? (get 'server))
              (non-empty-string? (get 'token))
              (body-map j)))))

;; Every route runs under the request's account (see account-http.rkt): the
;; session cookie decides, and the sign-in routes join the table.
(define api (wrap-routes-for-accounts api-routes (append node-routes platform-routes)))