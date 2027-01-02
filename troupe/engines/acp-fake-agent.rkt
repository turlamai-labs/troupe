#lang racket/base

;; A stand-in engine for the ACP client tests. It speaks just enough of
;; the protocol: initialize, session/new, one session/update chunk, one
;; permission request it waits on, and the end of the turn. Not a test
;; module; the test runs it as a subprocess the way the real engines run.

(require json
         racket/path
         racket/string)

(file-stream-buffer-mode (current-output-port) 'none)

(define (send msg)
  (write-string (jsexpr->string msg) (current-output-port))
  (newline (current-output-port))
  (flush-output (current-output-port)))

(define (answer id result)
  (send (hasheq 'jsonrpc "2.0" 'id id 'result result)))

(define cwd (box (current-directory)))
(let loop ()
  (define line (read-line (current-input-port) 'any))
  (when (string? line)
    (define msg (string->jsexpr line))
    (define id (hash-ref msg 'id #f))
    (define method (hash-ref msg 'method #f))
    (cond
      [(equal? method "initialize")
       (answer id (hasheq 'protocolVersion 1 'agentCapabilities (hasheq 'loadSession #f)))]
      [(equal? method "session/new")
       (define params (hash-ref msg 'params (hasheq)))
       (set-box! cwd (hash-ref params 'cwd (unbox cwd)))
       (define servers (hash-ref params 'mcpServers '()))
       (define model (hash-ref params 'model #f))
       ;; Record what the client sent, beside the history, so a test can
       ;; inspect the environment and the session/new params.
       (with-output-to-file (build-path (unbox cwd) "env.txt") #:exists 'truncate
         (lambda () (displayln (format "ANTHROPIC_MODEL=~a" (or (getenv "ANTHROPIC_MODEL") "")))))
       (when model
         (with-output-to-file (build-path (unbox cwd) "model.txt") #:exists 'truncate
           (lambda () (displayln model))))
       (cond
         ;; With FAKE_REJECT_MODEL set, the model field is refused the way
         ;; an older engine would reject an unknown session/new field.
         [(and model (equal? (getenv "FAKE_REJECT_MODEL") "1"))
          (send (hasheq 'jsonrpc "2.0" 'id id
                        'error (hasheq 'code -32602
                                      'message "Invalid params: unknown field 'model'")))]
         ;; With FAKE_REFUSE_MCP_SERVERS set, a session asked to start
         ;; servers is refused the way an engine refuses one it cannot
         ;; start; a session without servers is accepted.
         [(and (pair? servers) (equal? (getenv "FAKE_REFUSE_MCP_SERVERS") "1"))
          (send (hasheq 'jsonrpc "2.0" 'id id
                        'error (hasheq 'code -32603
                                      'message "Internal error: MCP servers did not become ready in time. {\"reason\":\"mcp_start_timeout\"}")))]
         [else (answer id (hasheq 'sessionId "fake-session"))])]
      [(equal? method "session/prompt")
       ;; The prompt as received, kept beside the history so a test can
       ;; see what the client sent (cwd is the conversation directory).
       (let ([text (string-join (for/list ([b (in-list (hash-ref (hash-ref msg 'params (hasheq)) 'prompt '()))])
                                   (hash-ref b 'text "")) "\n")])
         (with-output-to-file (build-path (unbox cwd) "prompt.txt") #:exists 'append
           (lambda () (displayln text)))
         ;; A prompt that says "hang" never answers, the way a stuck real
         ;; engine would stay silent. The test then aborts the turn from the
         ;; outside and checks the session is closed and the node polls again.
         (when (string-contains? (string-downcase text) "hang")
           (let hang () (define _ (read-line (current-input-port) 'any)) (hang))))
       (define (update u)
         (send (hasheq 'jsonrpc "2.0" 'method "session/update"
                       'params (hasheq 'sessionId "fake-session" 'update u))))
       (update (hasheq 'sessionUpdate "agent_message_chunk"
                       'content (hasheq 'type "text" 'text "pong")))
       ;; The tool call is announced, asked about, then reported as ended.
       (update (hasheq 'sessionUpdate "tool_call"
                       'toolCallId "t1" 'title "run make" 'kind "execute" 'status "pending"))
       ;; Ask before the tool call, and wait for the client's answer.
       (send (hasheq 'jsonrpc "2.0" 'id "agent-1" 'method "session/request_permission"
                     'params (hasheq 'sessionId "fake-session"
                                     'toolCall (hasheq 'toolCallId "t1" 'title "run make" 'kind "execute")
                                     'options (list (hasheq 'optionId "allow" 'name "Allow" 'kind "allow_once")
                                                    (hasheq 'optionId "deny" 'name "Deny" 'kind "reject_once")))))
       (define reply (string->jsexpr (read-line (current-input-port) 'any)))
       (define outcome (hash-ref (hash-ref reply 'result (hasheq)) 'outcome (hasheq)))
       (update (hasheq 'sessionUpdate "tool_call_update"
                       'toolCallId "t1" 'title "run make" 'kind "execute"
                       'status (if (equal? (hash-ref outcome 'optionId "") "allow") "completed" "failed")))
       (answer id (hasheq 'stopReason "end_turn"
                           'outcome (hash-ref outcome 'optionId "cancelled")))]
      [(equal? method "session/cancel") (void)]
      [(not method) (void)]
      [else (answer id (hasheq))])
    (loop)))
