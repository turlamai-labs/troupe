#lang racket/base

;; The engine-node protocol end to end over the self-hosted server: an
;; account signs in, a node registers and polls for jobs, a turn dispatched
;; to a node engine streams chunks, a tool call and a question back, the
;; answer reaches the node through the answer poll, and the turn finishes.
;; Covers the offline message, cancel, the node list, and closing the node.

(require json
         rackunit
         racket/async-channel
         racket/file
         racket/list
         racket/port
         racket/string
         racket/tcp
         "accounts.rkt"
         (only-in "node-server.rkt" nodes-reload! current-offline-age)
         (only-in "chat.rkt" current-question-timeout)
         "../../server.rkt")

(define port 8831)
(define root (make-temporary-file "troupe-node-test~a" 'directory))

(define-values (url shutdown)
  (parameterize ([troupe-root root]
                 ;; The timeout test below needs the hub's silence cutoff
                 ;; measured in fractions of a second; every answering turn
                 ;; finishes well before this.
                 [current-question-timeout 0.6]
                 ;; The offline cutoff is shrunk too: an event/answer poll
                 ;; must keep the node online past it while a turn waits.
                 [current-offline-age 0.8])
    (troupe-serve! #:port port)))
(define glaze-token (cadr (regexp-match #px"glaze-token=([a-z0-9]+)" url)))
(define glaze-cookie (string-append "glaze_token=" glaze-token))

;; ---------- HTTP helpers --------------------------------------------------------

(define (request method path [body #f] [headers '()] [ua "Mozilla/5.0 (iPhone) Safari/605"])
  (define payload (if body (string->bytes/utf-8 (jsexpr->string body)) #""))
  (define-values (in out) (tcp-connect "127.0.0.1" port))
  (fprintf out "~a ~a HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\nUser-Agent: ~a\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: ~a\r\n~a\r\n\r\n"
           method path ua (bytes-length payload)
           (string-join (map (lambda (h) (format "~a: ~a" (car h) (cdr h))) headers) "\r\n"))
  (write-bytes payload out)
  (close-output-port out)
  (define text (port->string in))
  (close-input-port in)
  text)

(define (strip-cr s) (if (eof-object? s) s (regexp-replace #rx"\r$" s "")))

(define (resp-status text) (cadr (regexp-match #px"HTTP/1\\.1 (\\d+)" text)))

(define (resp-header text name)
  (define head (car (string-split text "\r\n\r\n")))
  (define lowered (string-downcase name))
  (for/or ([line (in-list (string-split head "\r\n"))])
    (define kv (string-split line ":" #:trim? #t))
    (and (= (length kv) 2)
         (string=? (string-downcase (car kv)) lowered)
         (cadr kv))))

(define (resp-json text)
  (define m (regexp-match #px"\r\n\r\n(.*)$" text))
  (and m (string->jsexpr (cadr m))))

(define (post path body [headers '()])
  (resp-json (request "POST" path body headers)))

(define session-headers (lambda (token) (list (cons "Cookie" glaze-cookie)
                                              (cons "X-Troupe-Session" token))))

;; ---------- sign in -------------------------------------------------------------

(define claim (post "/api/account/claim" (hash 'name "主人" 'password "owner-pass-123")
                    (list (cons "Cookie" glaze-cookie))))
(check-true (hash-ref claim 'ok #f) (format "~s" claim))

;; Keep the test off the OS toast path: notifications are a system side
;; effect, and a non-ASCII title is outside what this suite asserts.
(define acct-id (first (account-ids)))
(make-directory* (account-workspace-dir acct-id default-workspace-id))
(with-output-to-file (build-path (account-workspace-dir acct-id default-workspace-id) "settings.json")
  (lambda () (display (jsexpr->string (hasheq 'notify.device #f))))
  #:exists 'replace)

(define login-text (request "POST" "/api/account/login"
                            (hash 'name "主人" 'password "owner-pass-123")
                            (list (cons "Cookie" glaze-cookie))))
(check-equal? (resp-status login-text) "200")
(define session (or (resp-header login-text "X-Troupe-Session")
                     (cadr (regexp-match #px"troupe_session=([a-f0-9]+)" login-text))))
(check-true (non-empty-string? session))

;; The node signs in separately, the way a desktop client does: closing
;; the node's session then leaves the page's own session signed in.
(define node-login-text (request "POST" "/api/account/login"
                                 (hash 'name "主人" 'password "owner-pass-123")
                                 (list (cons "Cookie" glaze-cookie))
                                 "troupe-node/Windows"))
(check-equal? (resp-status node-login-text) "200")
(define node-session (or (resp-header node-login-text "X-Troupe-Session")
                         (cadr (regexp-match #px"troupe_session=([a-f0-9]+)" node-login-text))))
(check-true (non-empty-string? node-session))

;; ---------- register the node ----------------------------------------------------

(define engines (list (hasheq 'id "claude-code" 'name "Claude Code" 'installed #t)))
(define runtimes (hasheq 'racket "9.0" 'python #f 'node "22.23.2"))
(define models (hasheq 'claude-code "claude-sonnet-4.5"))
(define register
  (post "/api/node/register" (hash 'name "MacBook Pro" 'platform "macos" 'engines engines 'runtimes runtimes 'models models)
        (session-headers node-session)))
(check-true (hash-ref register 'ok #f) (format "~s" register))
(define node-id (hash-ref register 'nodeId))
(check-equal? (hash-ref register 'interval) 25)

;; Re-registering on the same session returns the same nodeId.
(define again
  (post "/api/node/register" (hash 'name "MacBook Pro" 'platform "macos" 'engines engines)
        (session-headers node-session)))
(check-equal? (hash-ref again 'nodeId) node-id)

;; A heartbeat (re-register) refresh updates the reported default model in
;; place, then the first-reported value is restored for the checks below.
(define _refresh
  (post "/api/node/register"
        (hash 'name "MacBook Pro" 'platform "macos" 'engines engines
              'models (hasheq 'claude-code "claude-opus-4"))
        (session-headers node-session)))
(define nodes-mid (post "/api/nodes" #f (session-headers session)))
(define node-mid
  (for/or ([n (in-list (hash-ref nodes-mid 'nodes))])
    (and (equal? (hash-ref n 'nodeId) node-id) n)))
(check-equal? (hash-ref node-mid 'models) (hasheq 'claude-code "claude-opus-4"))
(post "/api/node/register"
      (hash 'name "MacBook Pro" 'platform "macos" 'engines engines
            'models (hasheq 'claude-code "claude-sonnet-4.5"))
      (session-headers node-session))

;; A restarted desktop signs in again and registers the same device:
;; it takes the node over under the same nodeId, so engines agents point
;; at keep working, and the earlier session is refused.
(define restart-login-text (request "POST" "/api/account/login"
                                    (hash 'name "主人" 'password "owner-pass-123")
                                    (list (cons "Cookie" glaze-cookie))
                                    "troupe-node/macOS"))
(define restart-session (or (resp-header restart-login-text "X-Troupe-Session")
                            (cadr (regexp-match #px"troupe_session=([a-f0-9]+)" restart-login-text))))
(define takeover
  (post "/api/node/register" (hash 'name "MacBook Pro" 'platform "macos" 'engines engines)
        (session-headers restart-session)))
(check-equal? (hash-ref takeover 'nodeId) node-id)
(define stale-poll (request "POST" "/api/node/poll"
                           (hash 'nodeId node-id 'engines engines)
                           (session-headers node-session)))
(check-equal? (resp-status stale-poll) "401")
;; After a server restart the records come back from nodes.json and
;; stay updatable: the same desktop registers again under its nodeId.
(nodes-reload!)
(define after-restart
  (post "/api/node/register" (hash 'name "MacBook Pro" 'platform "macos" 'engines engines)
        (session-headers restart-session)))
(check-equal? (hash-ref after-restart 'nodeId) node-id)
;; From here on the restarted desktop owns the node.
(define node-headers (session-headers restart-session))

(define nodes (post "/api/nodes" #f (session-headers session)))
(check-true (hash-ref nodes 'ok #f))
(define node-rec (first (hash-ref nodes 'nodes)))
(check-equal? (hash-ref node-rec 'name) "MacBook Pro")
(check-equal? (hash-ref node-rec 'platform) "macos")
(check-true (hash-ref node-rec 'online #f))
(check-equal? (length (hash-ref node-rec 'engines)) 1)
(check-true (non-empty-string? (hash-ref node-rec 'sessionId "")))
;; The reported runtimes are stored on the record and listed back.
(check-equal? (hash-ref node-rec 'runtimes)
              (hasheq 'racket "9.0" 'python #f 'node "22.23.2"))
;; The per-engine default model the node read is stored and listed back.
(check-equal? (hash-ref node-rec 'models) (hasheq 'claude-code "claude-sonnet-4.5"))

;; The node engine shows up in the engines list with the node fields.
(define engines-list (post "/api/engines" #f (session-headers session)))
(define node-engine-id (format "node:~a:claude-code" node-id))
(define listed
  (for/or ([e (in-list (hash-ref engines-list 'engines))]
           #:when (equal? (hash-ref e 'id) node-engine-id))
    e))
(check-not-false listed "the node engine is listed")
(check-equal? (hash-ref listed 'protocol) "node")
(check-equal? (hash-ref listed 'device) "MacBook Pro")
(check-equal? (hash-ref listed 'nodeId) node-id)
(check-true (hash-ref listed 'installed #f))
(check-equal? (hash-ref listed 'name) "Claude Code · MacBook Pro")
(check-equal? (hash-ref listed 'defaultModel #f) "claude-sonnet-4.5")

;; Rename: 1-40 chars, persisted to the record. An empty or too-long name
;; is refused.
(define rename-bad (post "/api/nodes/rename" (hash 'nodeId node-id 'name "") (session-headers session)))
(check-false (hash-ref rename-bad 'ok #f))
(define rename-long (post "/api/nodes/rename" (hash 'nodeId node-id 'name (make-string 41 #\A))
                          (session-headers session)))
(check-false (hash-ref rename-long 'ok #f))
(define renamed (post "/api/nodes/rename" (hash 'nodeId node-id 'name "我的 Mac")
                      (session-headers session)))
(check-true (hash-ref renamed 'ok #f) (format "~s" renamed))
(check-equal? (hash-ref (hash-ref renamed 'node) 'name) "我的 Mac")
(define nodes-after-rename (post "/api/nodes" #f (session-headers session)))
(check-equal? (hash-ref (first (hash-ref nodes-after-rename 'nodes)) 'name) "我的 Mac")

;; Default node: unset answers "auto"; the admin pins a node, then back to
;; auto; an unknown node is refused.
(define default-start (resp-json (request "GET" "/api/nodes/default" #f (session-headers session))))
(check-equal? (hash-ref default-start 'default) "auto")
(define default-set (post "/api/nodes/default" (hash 'default node-id) (session-headers session)))
(check-true (hash-ref default-set 'ok #f))
(define default-pinned (resp-json (request "GET" "/api/nodes/default" #f (session-headers session))))
(check-equal? (hash-ref default-pinned 'default) node-id)
(define default-bad (post "/api/nodes/default" (hash 'default "n_ghost") (session-headers session)))
(check-false (hash-ref default-bad 'ok #f))
(define default-auto (post "/api/nodes/default" (hash 'default "auto") (session-headers session)))
(check-true (hash-ref default-auto 'ok #f))

;; Hint reuse: the desktop sends its saved nodeId again; the same record is
;; reused, its renamed name kept, and no duplicate record appears.
(define hint-register
  (post "/api/node/register" (hash 'name "MacBook Pro" 'platform "macos" 'engines engines 'nodeId node-id)
        (session-headers restart-session)))
(check-equal? (hash-ref hint-register 'nodeId) node-id)
(define nodes-hint (post "/api/nodes" #f (session-headers session)))
(check-equal? (length (hash-ref nodes-hint 'nodes)) 1)
(check-equal? (hash-ref (first (hash-ref nodes-hint 'nodes)) 'name) "我的 Mac")

;; An agent bound to the node engine.
(define created
  (post "/api/agents/create" (hash 'fields (hash 'name "节点代理" 'engine node-engine-id))
        (session-headers session)))
(check-true (hash-ref created 'ok #f) (format "~s" created))
(define agent-id (hash-ref (hash-ref created 'agent) 'id))

;; ---------- one remote turn: chunk, tool, question, answer, done -----------------

(define (open-chat agent-id conversation text)
  (define-values (in out) (tcp-connect "127.0.0.1" port))
  (define payload (string->bytes/utf-8 (jsexpr->string (hash 'agent agent-id
                                                              'conversation conversation
                                                              'text text))))
  (define header-text (string-join (map (lambda (h) (format "~a: ~a" (car h) (cdr h)))
                                        (session-headers session)) "\r\n"))
  (fprintf out "POST /api/chat HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: ~a\r\n~a\r\n\r\n"
           (bytes-length payload) header-text)
  (write-bytes payload out)
  (close-output-port out)
  (read-line in)
  (let skip-headers ()
    (define l (strip-cr (read-line in)))
    (unless (or (eof-object? l) (string=? l "")) (skip-headers)))
  in)

(define (chat-thread agent-id conversation text)
  (define frames (make-async-channel))
  (define thr
    (thread (lambda ()
              (define in (open-chat agent-id conversation text))
              (define (emit ev dt)
                (when (non-empty-string? dt)
                  (async-channel-put frames (cons ev (string->jsexpr dt)))))
              (let loop ([ev #f] [dt ""])
                (define line (strip-cr (read-line in)))
                (cond
                  [(eof-object? line) (when ev (emit ev dt))]
                  [(string=? line "") (when ev (emit ev dt)) (loop #f "")]
                  [(string-prefix? line "event: ") (loop (substring line 7) dt)]
                  [(string-prefix? line "data: ") (loop ev (substring line 6))]
                  [else (loop ev dt)]))
              (close-input-port in))))
  (values thr frames))

(define conv "node-c1")
(define-values (chat-t1 frames1) (chat-thread agent-id conv "你好"))

;; The node polls and picks up the job.
(define poll (post "/api/node/poll" (hash 'nodeId node-id 'engines engines)
                   node-headers))
(check-true (hash-ref poll 'ok #f))
(define job (hash-ref poll 'job))
(check-not-false job)
(define job-id (hash-ref job 'jobId))
(check-equal? (hash-ref job 'conversation) conv)
(check-equal? (hash-ref job 'engine) "claude-code")
(check-true (non-empty-string? (hash-ref job 'text "")))
;; The engine's default model leaves the model selection empty on the node.
(check-equal? (hash-ref job 'model) "")
(check-equal? (hash-ref job 'skills) '())

;; While the job runs it shows up in the node's running list with its
;; conversation (title resolved from the history).
(define running-list
  (for/or ([n (in-list (hash-ref (post "/api/nodes" #f (session-headers session)) 'nodes))])
    (and (equal? (hash-ref n 'nodeId) node-id) n)))
(define running-conv (for/or ([r (in-list (hash-ref running-list 'running '()))])
                       (and (equal? (hash-ref r 'conversation) conv) r)))
(check-not-false running-conv)
(check-true (non-empty-string? (hash-ref running-conv 'title "")))
(check-equal? (hash-ref job 'agentId) agent-id)

(define (node-event payload)
  (post "/api/node/event" (hash-set (hash-set payload 'nodeId node-id) 'jobId job-id)
        node-headers))

(check-true (hash-ref (node-event (hash 'type "chunk" 'text "你")) 'ok #f))
(check-true (hash-ref (node-event (hash 'type "chunk" 'text "好")) 'ok #f))

;; Files the node wrote land under the conversation's directory (an
;; application page and a note alike); a path leaving it, or a dot entry
;; (the node's injected skills), is dropped.
(check-true (hash-ref
            (node-event (hash 'type "files"
                              'files (list (hasheq 'path "apps/30/index.html" 'content "<h1>看板</h1>")
                                           (hasheq 'path "apps/30/../../escape.txt" 'content "x")
                                           (hasheq 'path "notes/keep.txt" 'content "x"))))
                      'ok #f))
(define built-dir (build-path root "accounts" acct-id "workspaces" default-workspace-id "work" conv))
(define built-page (build-path built-dir "apps" "30" "index.html"))
(check-equal? (file->string built-page) "<h1>看板</h1>")
(check-false (file-exists? (build-path built-dir "apps" "escape.txt")))
(check-true (file-exists? (build-path built-dir "notes" "keep.txt")))
(check-true (hash-ref (node-event (hash 'type "files" 'files (list (hasheq 'path ".user_skills/tlai-note/SKILL.md" 'content "x")))) 'ok #f))
(check-false (file-exists? (build-path built-dir ".user_skills" "tlai-note" "SKILL.md")))
(check-true (hash-ref (node-event
                        (hash 'type "tool" 'tool (hasheq 'toolCallId "t1" 'title "git log" 'kind "execute" 'status "completed")))
                      'ok #f))
(check-true (hash-ref
            (node-event (hash 'type "question"
                              'question (hasheq 'id "q1" 'title "允许修改文件？"
                                                'options (list (hasheq 'id "allow" 'label "允许一次")))))
            'ok #f))

;; A turn blocked on the owner's reply stays online: the question event
;; refreshes lastSeen the way a poll does, so the node is not judged
;; offline while it waits for the answer.
(define lastSeen-before (hash-ref node-rec 'lastSeen 0))
(define nodes-while-question
  (for/or ([n (in-list (hash-ref (post "/api/nodes" #f (session-headers session)) 'nodes))])
    (and (equal? (hash-ref n 'nodeId) node-id) n)))
(check-true (hash-ref nodes-while-question 'online #f))
(check-true (>= (hash-ref nodes-while-question 'lastSeen 0) lastSeen-before))

(define (wait-frame frames name)
  (let loop ([kept '()])
    (define f (sync/timeout #f frames))
    (if (equal? (car f) name)
        (begin (for ([k (in-list (reverse kept))]) (async-channel-put frames k)) f)
        (loop (cons f kept)))))

;; The question reaches the page; the page answers it through the Core.
(define q-frame (wait-frame frames1 "question"))
(check-equal? (and q-frame (car q-frame)) "question")
(check-equal? (hash-ref (cdr q-frame) 'title) "允许修改文件？")
(check-equal? (list-ref (hash-ref (cdr q-frame) 'options) 0)
              (hasheq 'optionId "allow" 'name "允许一次" 'kind "other"))

(check-true (hash-ref (post "/api/chat/answer" (hash 'conversation conv 'optionId "allow")
                            (session-headers session))
                      'answered #t))

;; The node's answer poll gets the option the page picked.
(define answer (post "/api/node/answer" (hash 'nodeId node-id 'jobId job-id)
                     node-headers))
(check-true (hash-ref answer 'ok #f))
(check-equal? (hash-ref answer 'optionId) "allow")

(check-true (hash-ref (node-event (hash 'type "done" 'stopReason "end_turn")) 'ok #f))
(void (thread-wait chat-t1))

(define collected
  (let loop ([acc '()])
    (define v (sync/timeout 0 frames1))
    (if v (loop (cons v acc)) (reverse acc))))
(define chunk-text (string-join (map (lambda (f) (hash-ref (cdr f) 'text ""))
                                     (filter (lambda (f) (equal? (car f) "chunk")) collected)) ""))
(check-equal? chunk-text "你好")
;; The first SSE event names the node the turn runs on, before any chunk.
(define node-frame (car collected))
(check-equal? (car node-frame) "node")
(check-equal? (hash-ref (cdr node-frame) 'id) node-id)
(check-equal? (hash-ref (cdr node-frame) 'name) "我的 Mac")
(check-equal? (hash-ref (cdr node-frame) 'engine) "claude-code")
(check-true (ormap (lambda (f) (equal? (car f) "tool")) collected))
(check-equal? (hash-ref (cdr (last collected)) 'stopReason) "end_turn")

;; History: user entry, tool entry, question entry with the answer, agent entry.
(define history (hash-ref (post "/api/history" (hash 'conversation conv)
                                (session-headers session))
                          'events))
(define user-entry (for/or ([e (in-list history)] #:when (equal? (hash-ref e 'type) "user")) e))
(define agent-entry (for/or ([e (in-list history)] #:when (equal? (hash-ref e 'type) "agent")) e))
(define question-entry (for/or ([e (in-list history)] #:when (equal? (hash-ref e 'type) "question")) e))
(define tool-entry (for/or ([e (in-list history)] #:when (equal? (hash-ref e 'type) "tool")) e))
(check-equal? (hash-ref user-entry 'text) "你好")
(check-equal? (hash-ref agent-entry 'text) "你好")
(check-equal? (hash-ref agent-entry 'stopReason) "end_turn")
(check-equal? (hash-ref question-entry 'answer) "allow")
(check-equal? (hash-ref tool-entry 'toolCallId) "t1")
(check-equal? (hash-ref tool-entry 'title) "git log")
(check-equal? (hash-ref tool-entry 'kind) "execute")

;; An event for an unknown job is refused.
(define ghost (post "/api/node/event" (hash 'nodeId node-id 'jobId "j_ghost" 'type "chunk" 'text "x")
                    node-headers))
(check-false (hash-ref ghost 'ok #f))

;; ---------- offline node: the page gets the spec error message -------------------

(define dead-engine "node:n_dead:claude-code")
(define dead-created
  (post "/api/agents/create" (hash 'fields (hash 'name "离线代理" 'engine dead-engine))
        (session-headers session)))
(define dead-agent (hash-ref (hash-ref dead-created 'agent) 'id))
(define offline-text
  (request "POST" "/api/chat"
           (hash 'agent dead-agent 'conversation "node-offline" 'text "hi")
           (session-headers session)))
(define offline-body (or (cadr (regexp-match #px"\r\n\r\n(.*)$" offline-text)) ""))
(check-not-false (regexp-match #rx"节点「n_dead」现在离线，.* 无法运行"
                                offline-body))

;; An auto engine with no online node running that engine says so without
;; naming a device.
(define auto-created
  (post "/api/agents/create" (hash 'fields (hash 'name "自动代理" 'engine "node:auto:doubao"))
        (session-headers session)))
(define auto-agent (hash-ref (hash-ref auto-created 'agent) 'id))
(define auto-text
  (request "POST" "/api/chat"
           (hash 'agent auto-agent 'conversation "node-auto-offline" 'text "hi")
           (session-headers session)))
(define auto-body (or (cadr (regexp-match #px"\r\n\r\n(.*)$" auto-text)) ""))
(check-not-false (regexp-match #rx"没有在线的节点能运行 .*；请在设备页确认节点已连接"
                                auto-body))

;; An auto engine resolves to the online node that runs the engine.
(define on-created
  (post "/api/agents/create" (hash 'fields (hash 'name "自动在线" 'engine "node:auto:claude-code"))
        (session-headers session)))
(define on-agent (hash-ref (hash-ref on-created 'agent) 'id))
(define conv3 "node-c3")
(define-values (chat-t3 frames3) (chat-thread on-agent conv3 "hi"))
(define poll3 (post "/api/node/poll" (hash 'nodeId node-id 'engines engines) node-headers))
(define job3 (hash-ref poll3 'job))
(check-not-false job3)
(check-equal? (hash-ref job3 'conversation) conv3)
(define nf3 (wait-frame frames3 "node"))
(check-equal? (hash-ref (cdr nf3) 'id) node-id)
(check-equal? (hash-ref (cdr nf3) 'engine) "claude-code")
(void (post "/api/node/event"
      (hash 'nodeId node-id 'jobId (hash-ref job3 'jobId) 'type "done" 'stopReason "end_turn")
      node-headers))
(void (thread-wait chat-t3))

;; ---------- job carries the agent's model, whole skill directories and vault --

(define skill-md "---\ndescription: Short reports\nruntime: python\n---\nWrite short notes.\n")
(define skill-created
  (post "/api/skills" (hash 'name "writing" 'markdown skill-md) (session-headers session)))
(check-true (hash-ref skill-created 'ok #f) (format "~s" skill-created))

(define model-update
  (post "/api/agents/update"
        (hash 'fields (hash 'id agent-id 'model "sonnet" 'skills (list "writing")))
        (session-headers session)))
(check-true (hash-ref model-update 'ok #f) (format "~s" model-update))

;; First dispatch: the node reports no cached skills, so the job carries
;; the whole file list and the content hash. No vault is set yet.
(define conv4 "node-c4")
(define-values (chat-t4 frames4) (chat-thread agent-id conv4 "带上技能"))
(define poll4 (post "/api/node/poll" (hash 'nodeId node-id 'engines engines) node-headers))
(define job4 (hash-ref poll4 'job))
(check-not-false job4)
(check-equal? (hash-ref job4 'model) "sonnet")
(check-equal? (hash-ref job4 'vault) "")
(define job-skills (hash-ref job4 'skills))
(check-equal? (length job-skills) 1)
(define skill-dispatch (first job-skills))
(check-equal? (hash-ref skill-dispatch 'name) "writing")
(check-equal? (hash-ref skill-dispatch 'runtime) '("python"))
(define skill-hash (hash-ref skill-dispatch 'hash))
(check-true (non-empty-string? skill-hash))
(define skill-files (hash-ref skill-dispatch 'files))
(check-equal? (length skill-files) 1)
(check-equal? (hash-ref (first skill-files) 'path) "SKILL.md")
(check-equal? (hash-ref (first skill-files) 'content) skill-md)
(void (post "/api/node/event"
      (hash 'nodeId node-id 'jobId (hash-ref job4 'jobId) 'type "done" 'stopReason "end_turn")
      node-headers))
(void (thread-wait chat-t4))

;; The next poll reports the cached hash: the matching entry goes out
;; without its files.
(define conv5 "node-c5")
(define-values (chat-t5 frames5) (chat-thread agent-id conv5 "再来一轮"))
(define poll5
  (post "/api/node/poll"
        (hash 'nodeId node-id 'engines engines
              'skillHashes (hash 'writing skill-hash))
        node-headers))
(define job5 (hash-ref poll5 'job))
(check-not-false job5)
(define cached-skill (first (hash-ref job5 'skills)))
(check-equal? (hash-ref cached-skill 'name) "writing")
(check-equal? (hash-ref cached-skill 'hash) skill-hash)
(check-false (hash-ref cached-skill 'files #f) "unchanged skill omits its files")
(void (post "/api/node/event"
      (hash 'nodeId node-id 'jobId (hash-ref job5 'jobId) 'type "done" 'stopReason "end_turn")
      node-headers))
(void (thread-wait chat-t5))

;; A different hash means the node's copy is stale: files are resent.
(define conv6 "node-c6")
(define-values (chat-t6 frames6) (chat-thread agent-id conv6 "刷新技能"))
(define poll6
  (post "/api/node/poll"
        (hash 'nodeId node-id 'engines engines
              'skillHashes (hash 'writing "stale-hash"))
        node-headers))
(define job6 (hash-ref poll6 'job))
(check-not-false job6)
(check-equal? (hash-ref (first (hash-ref job6 'skills)) 'hash) skill-hash)
(check-true (pair? (hash-ref (first (hash-ref job6 'skills)) 'files)))
(void (post "/api/node/event"
      (hash 'nodeId node-id 'jobId (hash-ref job6 'jobId) 'type "done" 'stopReason "end_turn")
      node-headers))
(void (thread-wait chat-t6))


;; ---------- cancel: the remote turn ends immediately ----------------------------

(define conv2 "node-c2")
(define-values (chat-t2 frames2) (chat-thread agent-id conv2 "再来一轮"))
(define poll2 (post "/api/node/poll" (hash 'nodeId node-id 'engines engines)
                    node-headers))
(define job2 (hash-ref poll2 'job))
(define job2-id (hash-ref job2 'jobId))
(check-true (hash-ref (post "/api/node/event"
                            (hash 'nodeId node-id 'jobId job2-id 'type "chunk" 'text "partial")
                            node-headers)
                      'ok #f))

(define cancel (post "/api/chat/cancel" (hash 'conversation conv2) (session-headers session)))
(check-true (hash-ref cancel 'cancelled #f))

(define cancel-poll (post "/api/node/cancel" (hash 'nodeId node-id 'jobId job2-id)
                          node-headers))
(check-true (hash-ref cancel-poll 'cancelled #f))

(void (thread-wait chat-t2))
(define done2
  (for/or ([f (in-list (let loop ([acc '()])
                         (define v (sync/timeout 0 frames2))
                         (if v (loop (cons v acc)) (reverse acc))))]
           #:when (equal? (car f) "done"))
    (cdr f)))
(check-equal? (hash-ref done2 'stopReason) "cancelled")

;; The finished job answers the answer poll as finished, not waiting.
(define answer2 (post "/api/node/answer" (hash 'nodeId node-id 'jobId job2-id)
                      node-headers))
(check-true (hash-ref answer2 'finished #f))
(check-false (hash-ref answer2 'optionId #f))

;; ---------- timeout: a silent node's job is cancelled, then job-cancelled -----------

(define conv-t "node-timeout")
(define-values (chat-tt frames-t) (chat-thread agent-id conv-t "hang silently"))
(define poll-t (post "/api/node/poll" (hash 'nodeId node-id 'engines engines) node-headers))
(define job-t (hash-ref poll-t 'job))
(define job-t-id (hash-ref job-t 'jobId))
(check-not-false job-t)
;; One chunk, then silence: the hub times the job out and marks it cancelled.
(check-true (hash-ref (post "/api/node/event"
      (hash 'nodeId node-id 'jobId job-t-id 'type "chunk" 'text "x")
      node-headers) 'ok #f))
(define err-frame (wait-frame frames-t "error"))
(check-equal? (and err-frame (car err-frame)) "error")

;; A poll that still reports the held finished job gets job-cancelled, not a
;; silent 404, so the node stops that turn instead of picking up fresh work.
(define poll-cancelled
  (post "/api/node/poll" (hash 'nodeId node-id 'engines engines 'jobId job-t-id)
        node-headers))
(check-false (hash-ref poll-cancelled 'ok #f))
(check-equal? (hash-ref poll-cancelled 'code) "job-cancelled")
(check-true (hash-ref poll-cancelled 'cancelled #f))
(check-equal? (hash-ref poll-cancelled 'jobId) job-t-id)

;; After a timed-out/failed job the node still picks up the next one.
(define conv-next "node-next")
(define-values (chat-tn frames-n) (chat-thread agent-id conv-next "next"))
(define poll-n (post "/api/node/poll" (hash 'nodeId node-id 'engines engines) node-headers))
(define job-n (hash-ref poll-n 'job))
(check-not-false job-n)
(check-equal? (hash-ref job-n 'conversation) conv-next)
(void (post "/api/node/event"
      (hash 'nodeId node-id 'jobId (hash-ref job-n 'jobId) 'type "done" 'stopReason "end_turn")
      node-headers))
(void (thread-wait chat-tn))

;; The event endpoint answers the same way for a finished job.
(define ev-cancelled
  (post "/api/node/event" (hash 'nodeId node-id 'jobId job-t-id 'type "chunk" 'text "y")
        node-headers))
(check-false (hash-ref ev-cancelled 'ok #f))
(check-equal? (hash-ref ev-cancelled 'code) "job-cancelled")

;; The timeout leaves an error entry in the conversation history.
(define history-t (hash-ref (post "/api/history" (hash 'conversation conv-t)
                                  (session-headers session))
                            'events))
(check-true (for/or ([e (in-list history-t)] #:when (equal? (hash-ref e 'type) "error")) #t))
(void (thread-wait chat-tt))

;; ---------- close the node: session gone, record removed -------------------------

(define closed (post "/api/nodes/close" (hash 'nodeId node-id) (session-headers session)))
(check-true (hash-ref closed 'ok #f))
(check-equal? (hash-ref closed 'nodes) '())

(define nodes-after (post "/api/nodes" #f (session-headers session)))
(check-equal? (hash-ref nodes-after 'nodes) '())

;; The closed session no longer answers node routes.
(define poll-after (request "POST" "/api/node/poll" (hash 'nodeId node-id)
                            node-headers))
(check-equal? (resp-status poll-after) "401")

(delete-directory/files root)
(shutdown)
