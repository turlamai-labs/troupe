#lang racket/base

;; Engine nodes: desktop apps that reach the server outbound and offer
;; their local engines as remote turn targets. The server never connects
;; to a node; a node signs in with its account session, registers itself,
;; and long-polls for jobs. A job lives for one turn only: its chunks,
;; tool calls and questions flow back over the event routes, and the reply
;; is accumulated here until the turn ends.
;;
;; The node registry persists to `$TROUPE_ROOT/nodes.json`; the session
;; token stays in memory, so a closed session cannot be reused from the
;; file. Jobs are memory-only.

(require crypto
         glaze
         glaze/api-macros
         glaze/types
         (only-in glaze/api request-json-body)
         json
         racket/async-channel
         racket/file
         racket/list
         racket/path
         racket/set
         racket/string
         (only-in "../engines/registry.rkt" engine-by-id engine-name engine)
         (only-in web-server/http/response-structs response/full response?)
         (only-in "account-id.rkt" current-account current-workspace-id default-workspace-id)
         (only-in "accounts.rkt" troupe-root session-account session-close! session-close-by-id! session-prefix
                  account-default-node account-set-default-node!
                  find-workspace workspace-admin? with-workspace)
         (only-in "account-http.rkt" request-session-token request-admin current-http-request
                  read-only-response)
         (only-in "entitlements.rkt" workspace-expired? node-available?)
         (only-in "chat.rkt" current-question-timeout current-turn-options
                  current-remote-claim current-remote-start current-remote-wait
                  current-remote-cancel current-remote-answer)
         (only-in "history.rkt" history-append! history-summary current-history-dir)
         (only-in "settings.rkt" setting-ref)
         (only-in "skills.rkt" read-workspace-skill read-workspace-skill-runtime
                  read-workspace-skill-dispatch))

(provide node-routes
         node-engine-values
         install-node-hooks!
         nodes-reload!
         nodes-in-workspace
         load-nodes
         node-claim
         current-offline-age)

;; ---------- constants ----------------------------------------------------------

(define poll-interval 25)    ;; seconds a poll waits for a job
;; Seconds since lastSeen before a node is offline. A parameter so a test
;; can shrink the cutoff instead of waiting a minute.
(define current-offline-age (make-parameter 60))

;; ---------- node registry -----------------------------------------------------

(define nodes-box (box #f))
(define nodes-lock (make-semaphore 1))

(define (nodes-file) (build-path (troupe-root) "nodes.json"))

(define (load-nodes)
  (unless (unbox nodes-box)
    (define h (make-hash))
    (when (file-exists? (nodes-file))
      (with-handlers ([exn:fail? (lambda (_) (void))])
        (define j (string->jsexpr (file->string (nodes-file))))
        (for ([r (in-list (if (hash? j) (hash-ref j 'nodes '()) '()))])
          ;; A record from disk is made mutable again: the routes update it.
          (hash-set! h (hash-ref r 'nodeId "")
                     (make-hash (hash->list (hash-set r 'poll-ch (make-async-channel))))))))
    (set-box! nodes-box h))
  (unbox nodes-box))

;; Drops the in-memory registry so the next access reads nodes.json
;; again, the way a restart does.
(define (nodes-reload!)
  (call-with-semaphore nodes-lock
    (lambda () (set-box! nodes-box #f) (void))))

(define (save-nodes!)
  (make-directory* (troupe-root))
  (define records
    (for/list ([rec (in-list (hash-values (load-nodes)))])
      (hasheq 'nodeId (hash-ref rec 'nodeId)
              'account (hash-ref rec 'account)
              'name (hash-ref rec 'name)
              'platform (hash-ref rec 'platform)
              'engines (hash-ref rec 'engines)
              'runtimes (hash-ref rec 'runtimes #f)
              'models (hash-ref rec 'models #f)
              'workspace (hash-ref rec 'workspace default-workspace-id)
              'shared (and (hash-ref rec 'shared #f) #t)
              'lastSeen (hash-ref rec 'lastSeen 0))))
  (define tmp (path-add-extension (nodes-file) ".tmp"))
  (with-output-to-file tmp #:exists 'replace
    (lambda () (display (jsexpr->string (hasheq 'nodes records)))))
  (rename-file-or-directory tmp (nodes-file) #t))

(define (fresh-id prefix)
  (string-append prefix (bytes->hex-string (crypto-random-bytes 6))))

;; JSON hands objects over with string keys; the routes read symbols.
(define (symbolize v)
  (cond [(hash? v) (for/hasheq ([(k x) (in-hash v)])
                     (values (if (string? k) (string->symbol k) k) (symbolize x)))]
        [(list? v) (map symbolize v)]
        [else v]))

;; Normalizes the engines a node reports: a list of `{id, name, installed}`.
(define (normalize-engines value)
  (for/list ([e (in-list (if (list? value) value '()))]
             #:when (hash? e))
    (hasheq 'id (or (hash-ref e 'id (hash-ref e 'engineId "")) "")
            'name (or (hash-ref e 'name "") "")
            'installed (and (hash-ref e 'installed #f) #t))))

;; The runtimes a node reports: racket/python/node -> version string or
;; #f when absent here. An older client sends no runtimes at all; the
;; normalized value is #f then, which the page reads as unknown.
(define (normalize-runtimes value)
  (and (hash? value)
       (for/hasheq ([r (in-list '(racket python node))])
         (define v (hash-ref value r #f))
         (values r (and (string? v) (non-empty-string? (string-trim v))
                        (string-trim v))))))

;; The per-engine current default model the node read from its own config:
;; engine id -> model string or #f. An older client sends no models at all;
;; the normalized value is #f then, which the page reads as unknown.
(define (normalize-models value)
  (and (hash? value)
       (for/hasheq ([(k x) (in-hash value)])
         (values (if (string? k) (string->symbol k) k)
                 (and (string? x) (non-empty-string? (string-trim x))
                      (string-trim x))))))

;; Old clients sent "<Platform> · <hostname>"; the stored name is the
;; plain hostname, so the leading platform segment is stripped here too.
(define (strip-platform-prefix name)
  (define parts (string-split (or name "") " · "))
  (string-trim (if (>= (length parts) 2) (last parts) (or name ""))))

;; A fresh registration whose name collides with another node in the same
;; workspace (offline records included) gets a "(2)", "(3)" suffix.
(define (unique-node-name ws name)
  (define taken
    (for/set ([rec (in-list (hash-values (load-nodes)))]
              #:when (string=? (hash-ref rec 'workspace default-workspace-id) ws))
      (hash-ref rec 'name "")))
  (if (not (set-member? taken name))
      name
      (let loop ([n 2])
        (define candidate (format "~a (~a)" name n))
        (if (set-member? taken candidate)
            (loop (add1 n))
            candidate))))

;; Registered nodes in one workspace, offline records included.
(define (nodes-in-workspace ws-id)
  (length (for/list ([rec (in-list (hash-values (load-nodes)))]
                     #:when (string=? (hash-ref rec 'workspace default-workspace-id) ws-id))
            #t)))

;; lastSeen is whole seconds for the API; the online judgement also keeps a
;; millisecond stamp so a sub-second offline age (tests) is not decided by
;; which side of a second boundary a request lands on.
(define (see-node! rec)
  (hash-set! rec 'lastSeen (current-seconds))
  (hash-set! rec 'lastSeenMs (current-inexact-milliseconds)))

(define (node-online? rec)
  (> (* 1000 (current-offline-age))
     (- (current-inexact-milliseconds)
        (hash-ref rec 'lastSeenMs (* 1000 (hash-ref rec 'lastSeen 0))))))

;; A running turn reports events and answers through its own long polls, so
;; those requests refresh lastSeen too: a node blocked waiting for an owner's
;; reply must not be judged offline just because it is not polling.
(define (touch-node! rec)
  (call-with-semaphore nodes-lock
    (lambda () (see-node! rec))))

(define (find-node node-id)
  (call-with-semaphore nodes-lock
    (lambda () (hash-ref (load-nodes) node-id #f))))

(define (lookup-node account node-id)
  (define rec (find-node node-id))
  (and rec (equal? (hash-ref rec 'account) account) rec))

(define (session-alive? rec account)
  (equal? (session-account (hash-ref rec 'token #f)) account))

;; Registers the node. Returns (values outcome node-id): outcome is 'ok,
;; 'workspace-expired or 'node-limit; node-id is #f when refused. An
;; existing record (hint, same session or same-name takeover) is reused,
;; so re-registration does not count against the node limit.
(define (node-register! account token name platform engines runtimes models [hint #f])
  (define clean-name (strip-platform-prefix name))
  (define ws (current-workspace-id))
  (define ws-record (find-workspace ws))
  (call-with-semaphore nodes-lock
    (lambda ()
      ;; A saved nodeId hint names the record to reuse: the desktop sends
      ;; it again after a restart, so the record (and its user-given name)
      ;; survives. Without a hint the same session re-registers under its
      ;; nodeId; a new session from the same device (same account and
      ;; name) takes that node over, so a restarted desktop keeps the
      ;; engine ids agents use; its earlier session is refused from here on.
      (define hint-rec
        (and (non-empty-string? (or hint ""))
             (let ([rec (hash-ref (load-nodes) hint #f)])
               (and rec (equal? (hash-ref rec 'account) account) rec))))
      (define existing
        (or hint-rec
            (for/or ([rec (in-list (hash-values (load-nodes)))])
              (and (equal? (hash-ref rec 'account) account)
                   (or (equal? (hash-ref rec 'token #f) token)
                       (equal? (hash-ref rec 'name) clean-name))
                   rec))))
      (cond
        [(and (not existing) ws-record (workspace-expired? ws-record))
         (values 'workspace-expired #f)]
        [(and (not existing) ws-record
              (not (node-available? ws-record (nodes-in-workspace ws))))
         (values 'node-limit #f)]
        [else
         (define node-id (or (and existing (hash-ref existing 'nodeId)) (fresh-id "n_")))
         (define rec (or existing (make-hash (list (cons 'poll-ch (make-async-channel))))))
         (define previous (and existing (hash-ref existing 'token #f)))
         (hash-set! rec 'nodeId node-id)
         (hash-set! rec 'account account)
         ;; A hint-reused record keeps its user-given name; a fresh record's
         ;; name is made unique within the workspace. A same-name takeover
         ;; without a hint still adopts the reported name.
         (unless hint-rec
           (hash-set! rec 'name (if existing clean-name (unique-node-name ws clean-name))))
         (hash-set! rec 'platform platform)
         (hash-set! rec 'engines engines)
         ;; An older client reports no runtimes: keep whatever the record
         ;; already carried instead of wiping it to unknown.
         (when runtimes (hash-set! rec 'runtimes runtimes))
         ;; The per-engine default model refreshes every heartbeat; an older
         ;; client sends none, so keep the last reported map.
         (when models (hash-set! rec 'models models))
         (see-node! rec)
         (hash-set! rec 'token token)
         ;; The workspace the registering session belongs to; sharing stays
         ;; an opt-in kept across re-registration.
         (hash-set! rec 'workspace ws)
         (unless (hash-has-key? rec 'shared) (hash-set! rec 'shared #f))
         (hash-set! (load-nodes) node-id rec)
         (save-nodes!)
         ;; A take-over ends the earlier session and its waiting jobs.
         (when (and previous (not (equal? previous token)))
           (session-close! previous)
           (for ([job (in-list (hash-values jobs))]
                 #:when (and (equal? (hash-ref job 'nodeId) node-id)
                             (member (unbox (hash-ref job 'status)) '(pending))))
             (finish-job! job (hasheq 'status 'error 'message "设备重新连接了，请重发"
                                      'reply (unbox (hash-ref job 'reply))))))
         (values 'ok node-id)]))))

;; Conversations with a pending or running job on a node, titles resolved
;; from the conversation history.
(define (node-running-list node-id)
  (call-with-semaphore jobs-lock
    (lambda ()
      (for/list ([job (in-list (hash-values jobs))]
                 #:when (and (equal? (hash-ref job 'nodeId) node-id)
                             (member (unbox (hash-ref job 'status)) '(pending running))))
        (define conversation (hash-ref job 'conversation))
        (define summary (history-summary conversation))
        (hasheq 'conversation conversation
                'title (or (hash-ref summary 'title #f) ""))))))

;; A node is visible to an account when it is the account's own node, or
;; it was shared by its owner and sits in the account's current workspace.
;; This governs engine selection and claim; the nodes list itself shows
;; every node in the current workspace.
(define (node-visible? rec account)
  (or (string=? (hash-ref rec 'account "") account)
      (and (hash-ref rec 'shared #f)
           (string=? (hash-ref rec 'workspace default-workspace-id)
                     (current-workspace-id)))))

;; The nodes list: every node registered in the current workspace.
(define (node-same-workspace? rec)
  (string=? (hash-ref rec 'workspace default-workspace-id) (current-workspace-id)))

;; The node's own account, or an owner/admin of its workspace, may rename
;; or close it.
(define (node-manage-allowed? rec account)
  (or (string=? (hash-ref rec 'account "") account)
      (let ([ws (find-workspace (hash-ref rec 'workspace default-workspace-id))])
        (and ws (workspace-admin? account ws)))))

;; Whether the workspace a node belongs to is past its expiry; node
;; management (rename, share, close) is refused on a read-only workspace.
(define (node-workspace-expired? rec)
  (define ws (find-workspace (hash-ref rec 'workspace default-workspace-id)))
  (and ws (workspace-expired? ws)))

(define (node-record-value rec)
  (hasheq 'nodeId (hash-ref rec 'nodeId)
          'name (hash-ref rec 'name)
          'platform (hash-ref rec 'platform)
          'engines (hash-ref rec 'engines)
          'runtimes (hash-ref rec 'runtimes #f)
          'models (hash-ref rec 'models #f)
          'online (node-online? rec)
          'workspace (hash-ref rec 'workspace default-workspace-id)
          'shared (and (hash-ref rec 'shared #f) #t)
          'lastSeen (hash-ref rec 'lastSeen 0)
          'running (node-running-list (hash-ref rec 'nodeId))
          'sessionId (session-prefix (hash-ref rec 'token #f))))

(define (nodes-value account)
  (call-with-semaphore nodes-lock
    (lambda ()
      (for/list ([rec (in-list (hash-values (load-nodes)))]
                 #:when (node-same-workspace? rec))
        (node-record-value rec)))))

;; Engines the node reports, in the engines-list shape the page shows.
;; Selection follows the claim rule: the account's own nodes plus nodes
;; shared into the current workspace.
(define (node-engine-values account)
  (define visible
    (call-with-semaphore nodes-lock
      (lambda ()
        (for/list ([rec (in-list (hash-values (load-nodes)))]
                   #:when (node-visible? rec account))
          rec))))
  (append-map
   (lambda (rec)
     (define models (hash-ref rec 'models #f))
     (for/list ([e (in-list (hash-ref rec 'engines '()))])
       (define eid (hash-ref e 'id ""))
       (define default-model
         (and models (hash-ref models (string->symbol eid) (hash-ref models eid #f))))
       (define entry
         (hasheq 'id (format "node:~a:~a" (hash-ref rec 'nodeId) eid)
                 'name (format "~a · ~a" (hash-ref e 'name eid) (hash-ref rec 'name))
                 'protocol "node"
                 'installed (and (hash-ref e 'installed #f) #t)
                 'device (hash-ref rec 'name)
                 'nodeId (hash-ref rec 'nodeId)))
       (if default-model (hash-set entry 'defaultModel default-model) entry)))
   visible))

;; ---------- jobs ----------------------------------------------------------------

(define jobs-lock (make-semaphore 1))
(define jobs (make-hash))

(define (lookup-job job-id)
  (call-with-semaphore jobs-lock (lambda () (hash-ref jobs job-id #f))))

(define (pending-job node-id)
  (for/or ([job (in-list (hash-values jobs))]
           #:when (and (equal? (hash-ref job 'nodeId) node-id)
                       (eq? (unbox (hash-ref job 'status)) 'pending)))
    job))

(define (finish-job! job outcome)
  (call-with-semaphore jobs-lock
    (lambda ()
      (set-box! (hash-ref job 'status) (hash-ref outcome 'status))
      (set-box! (hash-ref job 'outcome) outcome)
      (async-channel-put (hash-ref job 'done-ch) #t)
      (async-channel-put (hash-ref job 'answer-ch) #f))))

;; Time left before a silent node is treated as gone, counted from its
;; last event so a slow but answering engine is not cut off early.
(define (remaining-timeout job)
  (define elapsed (- (current-seconds) (unbox (hash-ref job 'lastEvent))))
  (max 1 (- (current-question-timeout) elapsed)))

(define (node-start! node-id local-engine conversation prompt rules agent-id
                     model skills on-chunk on-question on-tool)
  (define job-id (fresh-id "j_"))
  (define job
    (hasheq 'id job-id
            'strict (hash-ref (current-turn-options) 'strict #f)
            'nodeId node-id
            'conversation conversation
            'engine local-engine
            'text prompt
            'instructions rules
            'agentId agent-id
            'model (or model "default")
            'skills (if (list? skills) skills '())
            'status (box 'pending)
            'reply (box "")
            'done-ch (make-async-channel)
            'answer-ch (make-async-channel)
            'question (box #f)
            'sinks (hasheq 'on-chunk on-chunk 'on-question on-question 'on-tool on-tool)
            'lastEvent (box (current-seconds))
            'workspace (current-workspace-id)
            'account (current-account)
            'outcome (box #f)))
  (call-with-semaphore jobs-lock (lambda () (hash-set! jobs job-id job)))
  (define rec (lookup-node (current-account) node-id))
  (when rec (async-channel-put (hash-ref rec 'poll-ch) job-id))
  job-id)

(define (node-wait! job-id)
  (define job (lookup-job job-id))
  (unless job (raise (exn:fail "node job not found" (current-continuation-marks))))
  (let loop ()
    (define waited (sync/timeout (remaining-timeout job) (hash-ref job 'done-ch)))
    (cond
      [(not waited)
       ;; A pending question means the turn is blocked on an owner's reply,
       ;; not on a silent node; say so instead of blaming the engine.
       (define message
         (if (unbox (hash-ref job 'question))
             "等待授权超时，请重试并在提示出现时允许"
             "引擎节点在超时时间内没有回应。"))
       (finish-job! job (hasheq 'status 'error 'cancelled #t
                                'message message
                                'reply (unbox (hash-ref job 'reply))))
       (define outcome (unbox (hash-ref job 'outcome)))
       (raise (exn:fail (hash-ref outcome 'message "") (current-continuation-marks)))
      ]
      [else
       (define outcome (unbox (hash-ref job 'outcome)))
       (when (eq? (hash-ref outcome 'status) 'error)
         (raise (exn:fail (hash-ref outcome 'message "") (current-continuation-marks))))
       outcome])))

(define (node-cancel! job-id)
  (define job (lookup-job job-id))
  (and job
       (let ([status (unbox (hash-ref job 'status))])
         (if (member status '(pending running))
             (begin (finish-job! job (hasheq 'status 'cancelled
                                              'cancelled #t
                                              'stopReason "cancelled"
                                              'reply (unbox (hash-ref job 'reply))))
                    #t)
             #f))))

(define (node-answer! conversation option-id)
  (define job
    (for/or ([candidate (in-list (hash-values jobs))])
      (and (equal? (hash-ref candidate 'conversation) conversation)
           (member (unbox (hash-ref candidate 'status)) '(pending running))
           candidate)))
  (if job
      (let ([q (unbox (hash-ref job 'question))])
        (when q
          (history-append! conversation
            (hash 'type "question"
                  'title (hash-ref q 'title "")
                  'kind (hash-ref q 'kind "other")
                  'options (for/list ([o (in-list (hash-ref q 'options '()))])
                             (hash-ref o 'name ""))
                  'answer (or option-id "refused"))))
        (async-channel-put (hash-ref job 'answer-ch) option-id)
        #t)
      #f))

;; ---------- remote claim for the chat layer ------------------------------------

(define (engine-report-name rec local)
  (and rec
       (for/or ([e (in-list (hash-ref rec 'engines '()))]
                #:when (equal? (hash-ref e 'id "") local))
         (hash-ref e 'name ""))))

;; The engine's name as the owner knows it: what the node reported, else
;; the registry's name, else the bare id. Never a node:… id.
(define (engine-label rec local)
  (or (engine-report-name rec local)
      (let ([e (engine-by-id local)]) (and e (engine-name e)))
      local))

;; Visible online nodes of the account, most recently seen first.
(define (online-nodes account)
  (sort (for/list ([rec (in-list (hash-values (load-nodes)))]
                   #:when (and (node-visible? rec account) (node-online? rec)))
          rec)
        > #:key (lambda (r) (hash-ref r 'lastSeen 0))))

;; Maps a `node:<nodeId>:<engine>` or `node:auto:<engine>` engine id to
;; its descriptor hash (`id`, `name`, `engine`), or raises when no online
;; node can run it. Local engine ids fall through to #f.
(define (node-claim engine-id)
  (define m (regexp-match #rx"^node:([^:]+):(.+)$" engine-id))
  (and m
       (let* ([node-key (cadr m)] [local (caddr m)] [account (current-account)]
              [auto? (equal? node-key "auto")]
              [fixed (and (not auto?) (find-node node-key))]
              [rec
               (if auto?
                   (for/or ([candidate (in-list (online-nodes account))])
                     (and (member local (map (lambda (e) (hash-ref e 'id ""))
                                             (hash-ref candidate 'engines '())))
                          candidate))
                   fixed)])
         (cond
           ;; A node the account may not use (not its own, not shared into
           ;; this workspace) is refused before anything is dispatched.
           [(and fixed (not (node-visible? fixed account)))
            (raise (exn:fail
                    (format "节点「~a」只供它的所有者使用" (hash-ref fixed 'name node-key))
                    (current-continuation-marks)))]
           [(not rec)
            (raise (exn:fail
                    (if auto?
                        (format "没有在线的节点能运行 ~a；请在设备页确认节点已连接" (engine-label #f local))
                        (format "节点「~a」现在离线，~a 无法运行"
                                (or (and fixed (hash-ref fixed 'name "")) node-key)
                                (engine-label fixed local)))
                    (current-continuation-marks)))]
           [(and (not auto?) (not (node-online? rec)))
            (raise (exn:fail (format "节点「~a」现在离线，~a 无法运行"
                                     (hash-ref rec 'name node-key) (engine-label rec local))
                             (current-continuation-marks)))]
         )
         (hasheq 'id (hash-ref rec 'nodeId)
                 'name (hash-ref rec 'name)
                 'engine local))))

(define (install-node-hooks!)
  (current-remote-claim node-claim)
  (current-remote-start node-start!)
  (current-remote-wait node-wait!)
  (current-remote-cancel node-cancel!)
  (current-remote-answer node-answer!))

;; ---------- node-facing routes --------------------------------------------------

(define (node-json data)
  (response/full 200 #"OK" (current-seconds) #"application/json; charset=utf-8" '()
                 (list (string->bytes/utf-8 (jsexpr->string data)))))

(define (node-error-response status code message)
  (response/full status #"Error" (current-seconds) #"application/json; charset=utf-8" '()
                 (list (string->bytes/utf-8 (jsexpr->string (hasheq 'ok #f 'error message 'code code 'message message))))))

;; A node still holding a job the hub has already finished (a timeout or a
;; user cancel) is told plainly through `job-cancelled` instead of a silent
;; 404, so it stops its engine right away and goes back to polling.
(define (job-cancelled-response job)
  (define outcome (unbox (hash-ref job 'outcome)))
  (node-json (hasheq 'ok #f 'error "job-cancelled" 'code "job-cancelled"
                     'cancelled (hash-ref outcome 'cancelled #f)
                     'jobId (hash-ref job 'id))))

(define (job-finished? job)
  (not (member (unbox (hash-ref job 'status)) '(pending running))))

;; The enabled skills as the node needs them: name, content hash and the
;; whole file list. A name the library no longer has is skipped. `known`
;; maps the skill names the node already holds to the hash it cached; an
;; entry whose hash matches goes out without files, so an unchanged skill
;; is not resent every turn.
(define (job-skill-values job known)
  ;; The poll body arrives symbolized, so accept keys either way.
  (define known-str
    (for/hash ([(k v) (in-hash known)])
      (values (if (symbol? k) (symbol->string k) k) v)))
  (define (dispatch name)
    (define entry (read-workspace-skill-dispatch name))
    (define runtime (read-workspace-skill-runtime name))
    (and entry
         (let* ([hash (hash-ref entry 'hash)]
                [base (hasheq 'name name 'hash hash 'runtime runtime)])
           (if (equal? (hash-ref known-str name #f) hash)
               base
               (hash-set base 'files (hash-ref entry 'files))))))
  (filter values
          (for/list ([name (in-list (hash-ref job 'skills '()))])
            (dispatch name))))

;; The notes directory the owner set for the workspace; empty when unset.
;; The node substitutes `{vault}` in the unpacked skill files with it.
(define (job-vault) (or (setting-ref "workspace.vault" "") ""))

(define (job-value job known)
  (define model (hash-ref job 'model "default"))
  (hasheq 'jobId (hash-ref job 'id)
          'strict (hash-ref job 'strict #f)
          'conversation (hash-ref job 'conversation)
          'engine (hash-ref job 'engine)
          'text (hash-ref job 'text)
          'instructions (hash-ref job 'instructions "")
          'agentId (hash-ref job 'agentId #f)
          ;; The engine's default model is an empty selection, not a
          ;; model id the node has to know about.
          'model (if (string=? model "default") "" model)
          'vault (job-vault)
          'skills (job-skill-values job known)))

(define (node-poll! rec engines held-job-id known [models #f])
  (call-with-semaphore nodes-lock
    (lambda ()
      (hash-set! rec 'engines engines)
      (when models (hash-set! rec 'models models))
      (see-node! rec)))
  (save-nodes!)
  (define node-id (hash-ref rec 'nodeId))
  ;; The node reports the job it still thinks it holds. If that job already
  ;; finished on the hub, answer job-cancelled so the node stops that turn
  ;; instead of picking up a new one while the stale engine is still running.
  (define held (and (non-empty-string? (or held-job-id "")) (lookup-job held-job-id)))
  (cond
    [(and held (equal? (hash-ref held 'nodeId) node-id) (job-finished? held))
     (job-cancelled-response held)]
    [else
     ;; Pollers wait up to poll-interval; a stale wake from an earlier job is
     ;; drained here so it cannot short-circuit a still-waiting next dispatch.
     (define deadline (+ (current-seconds) poll-interval))
     (define (pending? job)
       (and job
            (equal? (hash-ref job 'nodeId) node-id)
            (eq? (unbox (hash-ref job 'status)) 'pending)))
     ;; A wake value left over from a finished job is drained and skipped;
     ;; only a still-pending job is handed to the node.
     (define (next)
       (or (pending-job node-id)
           (let ([remaining (- deadline (current-seconds))])
             (and (> remaining 0)
                  (let ([wake (sync/timeout remaining (hash-ref rec 'poll-ch))])
                    (and wake (lookup-job wake)))))))
     (let loop ([job (next)])
       (cond
         [(pending? job)
          (set-box! (hash-ref job 'status) 'running)
          (with-workspace (hash-ref job 'account) (hash-ref job 'workspace)
            (lambda () (node-json (hasheq 'ok #t 'job (job-value job known)))))]
         [(> (current-seconds) deadline)
          (node-json (hasheq 'ok #t 'job #f))]
         [else (loop (next))]))]))

(define (node-event! job body)
  (define conversation (hash-ref job 'conversation))
  (define sinks (hash-ref job 'sinks))
  (define reply (hash-ref job 'reply))
  (define type (hash-ref body 'type ""))
  (set-box! (hash-ref job 'lastEvent) (current-seconds))
  (define result (case type
    [("chunk")
     (define text (hash-ref body 'text ""))
     (set-box! reply (string-append (unbox reply) text))
     (define on-chunk (hash-ref sinks 'on-chunk #f))
     (when on-chunk (on-chunk text))]
    [("tool")
     (define tool (hash-ref body 'tool (hasheq)))
     ;; A node forwards the ACP update as it came: toolCallId, title,
     ;; kind, status. The id/name spelling is accepted too.
     (define event
       (hasheq 'type "tool"
               'toolCallId (or (hash-ref tool 'toolCallId #f) (hash-ref tool 'id ""))
               'title (or (hash-ref tool 'title #f) (hash-ref tool 'name ""))
               'kind (hash-ref tool 'kind "other")
               'status (hash-ref tool 'status "")))
     (history-append! conversation event)
     (define on-tool (hash-ref sinks 'on-tool #f))
     (when on-tool (on-tool event))]
    [("files")
     ;; Files the node wrote in the conversation's directory (an
     ;; application under apps/<id>/, a note, anything the turn produced),
     ;; stored as a local engine would have. Dot entries are the node's
     ;; own (skills, memory) and never come back.
     (for ([f (in-list (hash-ref body 'files '()))]
           #:when (hash? f))
       (define rel (hash-ref f 'path ""))
       (define content (hash-ref f 'content ""))
       (when (and (non-empty-string? rel)
                  (not (string-prefix? rel "/"))
                  (not (string-contains? rel "\\"))
                  (not (for/or ([part (in-list (string-split rel "/"))])
                         (or (string=? part "") (string=? part "..") (string-prefix? part "."))))
                  (<= (string-length content) 4000000))
         (with-workspace (hash-ref job 'account (current-account)) (hash-ref job 'workspace default-workspace-id)
           (lambda ()
             (define file (build-path (current-history-dir) conversation rel))
             (make-directory* (path-only file))
             (with-output-to-file file #:exists 'replace
               (lambda () (display content)))))))]
    [("question")
     (define q (hash-ref body 'question (hasheq)))
     (define options
       (for/list ([o (in-list (hash-ref q 'options '()))])
         ;; An option without an id is named by its kind (a permission
         ;; request offers allow_once / reject_once that way).
         (hasheq 'optionId (let ([id (hash-ref o 'id "")]) (if (non-empty-string? id) id (hash-ref o 'kind "")))
                 'name (hash-ref o 'label (hash-ref o 'name ""))
                 'kind (hash-ref o 'kind "other"))))
     (define question
       (hasheq 'id (hash-ref q 'id "")
               'title (hash-ref q 'title "")
               'kind (hash-ref q 'kind "other")
               'options options))
     (set-box! (hash-ref job 'question) question)
     (define on-question (hash-ref sinks 'on-question #f))
     (when on-question (on-question question))]
    [("done")
     (finish-job! job (hasheq 'status 'done
                              'stopReason (hash-ref body 'stopReason "end_turn")
                              'reply (unbox reply)))]
    [("error")
     (finish-job! job (hasheq 'status 'error
                              'message (hash-ref body 'message "")
                              'reply (unbox reply)))]
    [else (node-error-response 400 "bad-event" "unknown event type")]))
  ;; The unknown-type branch already returned a response; known types
  ;; fall through with #f and the route answers ok.
  (if (response? result) result #f))

(define (node-answer-poll! job)
  (define status (unbox (hash-ref job 'status)))
  (if (member status '(done cancelled error))
      (node-json (hasheq 'ok #t 'optionId #f 'finished #t))
      (let ([v (sync/timeout (current-question-timeout) (hash-ref job 'answer-ch))])
        ;; finished #f tells the node to keep waiting, not to refuse.
        (node-json (hasheq 'ok #t 'optionId v 'finished #f)))))

(define (node-close! account node-id)
  (define rec (find-node node-id))
  (if (and rec (node-manage-allowed? rec account))
      (begin
        ;; The token lives only in memory: a node record loaded from disk
        ;; (after a restart) has none, and then there is no session to end.
 (let ([token (hash-ref rec 'token #f)])
   (when (non-empty-string? token) (session-close! token)))
        (call-with-semaphore nodes-lock (lambda () (hash-remove! (load-nodes) node-id)))
        (save-nodes!)
        (for ([job (in-list (hash-values jobs))]
              #:when (equal? (hash-ref job 'nodeId) node-id))
          (finish-job! job (hasheq 'status 'error 'message "设备已下线"
                                   'reply (unbox (hash-ref job 'reply)))))
        (nodes-value account))
      #f))

;; Shared auth check for the node-facing routes: #f is "no such node",
;; 'session-dead is a closed or superseded session, otherwise the record.
;; The session must be the one that registered the node: a device that
;; signed in again takes the node over, and its earlier session loses it.
(define (node-auth-response account node-id)
  (define rec (lookup-node account node-id))
  (define token (request-session-token (current-http-request)))
  (cond [(not rec) (node-error-response 404 "no-such-node" "no such node")]
        [(not (and token (session-alive? rec account)
                   (equal? (hash-ref rec 'token #f) token)))
         (node-error-response 401 "session-expired" "session closed; sign in again")]
        [else rec]))

(define (node-event-route body)
  (define account (current-account))
  (define node-id (hash-ref body 'nodeId ""))
  (define job-id (hash-ref body 'jobId ""))
  (define rec (node-auth-response account node-id))
  (cond
    [(response? rec) rec]
    [else
     (touch-node! rec)
     (define job (lookup-job job-id))
     (cond
       [(or (not job) (not (equal? (hash-ref job 'nodeId) node-id)))
        (node-error-response 404 "no-such-job" "no such job")]
       [(job-finished? job) (job-cancelled-response job)]
       [else (or (node-event! job body) (node-json (hasheq 'ok #t)))])]))

(define (node-job-response account node-id job-id)
  (define rec (node-auth-response account node-id))
  (if (response? rec)
      rec
      (let ([job (lookup-job job-id)])
        (if (or (not job) (not (equal? (hash-ref job 'nodeId) node-id)))
            (node-error-response 404 "no-such-job" "no such job")
            job))))

(define node-name-max 40)

(define (node-rename! account node-id name)
  (define rec (find-node node-id))
  (and rec (node-manage-allowed? rec account)
       (begin
         (call-with-semaphore nodes-lock (lambda () (hash-set! rec 'name name)))
         (save-nodes!)
         (node-record-value rec))))

;; Sharing is the owner's opt-in: only the node's own account flips it.
(define (node-share! account node-id shared)
  (define rec (find-node node-id))
  (and rec (string=? (hash-ref rec 'account "") account)
       (begin
         (call-with-semaphore nodes-lock (lambda () (hash-set! rec 'shared (and shared #t))))
         (save-nodes!)
         (node-record-value rec))))

(define-api-routes node-routes
  [(POST "api/node/register" #:returns GValue)
   (node-register [name GString] [platform GString] [engines GValue] [nodeId GString ""]
                  [runtimes (goptional GValue) #f] [models (goptional GValue) #f])
   (define token (request-session-token (current-http-request)))
   (if (not token)
       (node-error-response 401 "account-required" "sign in first")
       (let-values ([(outcome node-id)
                     (node-register! (current-account) token name platform
                                     (normalize-engines (symbolize engines))
                                     (normalize-runtimes (symbolize runtimes))
                                     (normalize-models (symbolize models))
                                     (if (string=? nodeId "") #f nodeId))])
         (case outcome
           [(workspace-expired) (node-error-response 403 "workspace-expired" "已到期，请联系开通方")]
           [(node-limit) (node-error-response 403 "node-limit" "节点数已达上限")]
           [else (node-json (hasheq 'ok #t 'nodeId node-id 'interval poll-interval))])))]

  [(POST "api/node/poll" #:returns GValue)
   (node-poll [nodeId GString] [engines GValue] [jobId (goptional GString) ""]
              [skillHashes (goptional GValue) (hasheq)] [models (goptional GValue) #f])
   (define rec (node-auth-response (current-account) nodeId))
   (if (response? rec) rec
       (node-poll! rec (normalize-engines (symbolize engines)) jobId
                   (symbolize skillHashes) (normalize-models (symbolize models))))]

  [(POST "api/node/event" #:returns GValue)
   (node-event)
   (node-event-route (symbolize (request-json-body (current-http-request))))]

  [(POST "api/node/answer" #:returns GValue)
   (node-answer [nodeId GString] [jobId GString])
   (define job (node-job-response (current-account) nodeId jobId))
   (if (response? job) job
       (let ([rec (find-node nodeId)])
         (when rec (touch-node! rec))
         (node-answer-poll! job)))]

  [(POST "api/node/cancel" #:returns GValue)
   (node-cancel [nodeId GString] [jobId GString])
   (define job (node-job-response (current-account) nodeId jobId))
   (if (response? job) job
       (let ([finished? (job-finished? job)])
         (node-json (hasheq 'ok #t 'cancelled finished? 'finished finished?))))]

  [(POST "api/nodes" #:returns GValue)
   (nodes)
   (node-json (hasheq 'ok #t 'nodes (nodes-value (current-account))
                       'default (account-default-node (current-account))))]

  [(POST "api/nodes/rename" #:returns GValue)
   (nodes-rename [nodeId GString] [name GString])
   (define account (current-account))
   (define trimmed (string-trim name))
   (define target (find-node nodeId))
   (cond
     [(not target)
      (node-error-response 404 "no-such-node" "no such node")]
     [(not (node-manage-allowed? target account))
      (node-error-response 403 "not-allowed" "only the node's owner or a workspace admin can rename it")]
     [(node-workspace-expired? target)
      (node-error-response 403 "workspace-expired" "已到期，请联系开通方")]
     [(or (string=? trimmed "") (> (string-length trimmed) node-name-max))
      (node-error-response 400 "bad-name" "name must be 1-40 characters")]
     [else
      (define result (node-rename! account nodeId trimmed))
      (if result
          (node-json (hasheq 'ok #t 'node result))
          (node-error-response 404 "no-such-node" "no such node"))])]

  [(GET "api/nodes/default" #:returns GValue)
   (nodes-default-get)
   (node-json (hasheq 'ok #t 'default (account-default-node (current-account))))]

  [(POST "api/nodes/default" #:returns GValue)
   (nodes-default-set [default GString])
   (define account (current-account))
   (cond
     [(not (request-admin (current-http-request)))
      (node-error-response 403 "admin-only" "only the admin can set the default node")]
     [(not (or (string=? default "auto") (lookup-node account default)))
      (node-error-response 400 "bad-node" "unknown node")]
     [else
      (account-set-default-node! account default)
      (node-json (hasheq 'ok #t 'default default))])]

  [(POST "api/nodes/share" #:returns GValue)
   (nodes-share [nodeId GString] [shared GBool])
   (define target (find-node nodeId))
   (cond
     [(and target (node-workspace-expired? target))
      (node-error-response 403 "workspace-expired" "已到期，请联系开通方")]
     [else
      (define result (node-share! (current-account) nodeId shared))
      (if result
          (node-json (hasheq 'ok #t 'node result))
          (node-error-response 403 "not-owner" "only the node's owner can share it"))])]

  [(POST "api/nodes/close" #:returns GValue)
   (nodes-close [nodeId GString])
   (define account (current-account))
   (define target (find-node nodeId))
   (cond
     [(not target)
      (node-error-response 404 "no-such-node" "no such node")]
     [(not (node-manage-allowed? target account))
      (node-error-response 403 "not-allowed" "only the node's owner or a workspace admin can close it")]
     [(node-workspace-expired? target)
      (node-error-response 403 "workspace-expired" "已到期，请联系开通方")]
     [else
      (define result (node-close! account nodeId))
      (node-json (hasheq 'ok #t 'nodes result))])])
