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
         (only-in "node-server.rkt" nodes-reload!)
         "../../server.rkt")

(define port 8831)
(define root (make-temporary-file "troupe-node-test~a" 'directory))

(define-values (url shutdown)
  (parameterize ([troupe-root root])
    (troupe-serve! #:port port)))
(define glaze-token (cadr (regexp-match #px"glaze-token=([a-z0-9]+)" url)))
(define glaze-cookie (string-append "glaze_token=" glaze-token))

;; ---------- HTTP helpers --------------------------------------------------------

(define (request method path [body #f] [headers '()])
  (define payload (if body (string->bytes/utf-8 (jsexpr->string body)) #""))
  (define-values (in out) (tcp-connect "127.0.0.1" port))
  (fprintf out "~a ~a HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: ~a\r\n~a\r\n\r\n"
           method path (bytes-length payload)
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
(with-output-to-file (build-path (account-dir acct-id) "settings.json")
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
                                 (list (cons "Cookie" glaze-cookie))))
(check-equal? (resp-status node-login-text) "200")
(define node-session (or (resp-header node-login-text "X-Troupe-Session")
                         (cadr (regexp-match #px"troupe_session=([a-f0-9]+)" node-login-text))))
(check-true (non-empty-string? node-session))

;; ---------- register the node ----------------------------------------------------

(define engines (list (hasheq 'id "claude-code" 'name "Claude Code" 'installed #t)))
(define register
  (post "/api/node/register" (hash 'name "MacBook Pro" 'platform "macos" 'engines engines)
        (session-headers node-session)))
(check-true (hash-ref register 'ok #f) (format "~s" register))
(define node-id (hash-ref register 'nodeId))
(check-equal? (hash-ref register 'interval) 25)

;; Re-registering on the same session returns the same nodeId.
(define again
  (post "/api/node/register" (hash 'name "MacBook Pro" 'platform "macos" 'engines engines)
        (session-headers node-session)))
(check-equal? (hash-ref again 'nodeId) node-id)

;; A restarted desktop signs in again and registers the same device:
;; it takes the node over under the same nodeId, so engines agents point
;; at keep working, and the earlier session is refused.
(define restart-login-text (request "POST" "/api/account/login"
                                    (hash 'name "主人" 'password "owner-pass-123")
                                    (list (cons "Cookie" glaze-cookie))))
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

;; An agent bound to the node engine.
(define created
  (post "/api/agents/create" (hash 'fields (hash 'name "节点代理" 'engine node-engine-id))
        (session-headers session)))
(check-true (hash-ref created 'ok #f) (format "~s" created))
(define agent-id (hash-ref (hash-ref created 'agent) 'id))

;; ---------- one remote turn: chunk, tool, question, answer, done -----------------

(define (open-chat conversation text)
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

(define (chat-thread conversation text)
  (define frames (make-async-channel))
  (define thr
    (thread (lambda ()
              (define in (open-chat conversation text))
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
(define-values (chat-t1 frames1) (chat-thread conv "你好"))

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
(check-equal? (hash-ref job 'agentId) agent-id)

(define (node-event payload)
  (post "/api/node/event" (hash-set (hash-set payload 'nodeId node-id) 'jobId job-id)
        node-headers))

(check-true (hash-ref (node-event (hash 'type "chunk" 'text "你")) 'ok #f))
(check-true (hash-ref (node-event (hash 'type "chunk" 'text "好")) 'ok #f))
(check-true (hash-ref (node-event
                        (hash 'type "tool" 'tool (hasheq 'id "t1" 'name "git log" 'status "completed")))
                      'ok #f))
(check-true (hash-ref
            (node-event (hash 'type "question"
                              'question (hasheq 'id "q1" 'title "允许修改文件？"
                                                'options (list (hasheq 'id "allow" 'label "允许一次")))))
            'ok #f))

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
(check-not-false (regexp-match #rx"引擎 .* 在设备 .* 上，这台设备现在离线。请在那台电脑上打开 Troupe 桌面端并登录。"
                                offline-body))

;; ---------- cancel: the remote turn ends immediately ----------------------------

(define conv2 "node-c2")
(define-values (chat-t2 frames2) (chat-thread conv2 "再来一轮"))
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
