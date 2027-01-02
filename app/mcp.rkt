#lang racket/base

;; The Troupe MCP server: the operation table as tools an engine can call
;; from inside a conversation. The main use is delegation. An agent asks
;; another agent a question through `chat` and gets the reply in the same
;; turn, so work moves between agents without the owner relaying it.
;;
;;   racket app/mcp.rkt <        run by the engine over stdio
;;
;; It is the same table the CLI and the shell use; this file only adapts
;; it to MCP (mcp-stdio). Depth: a session started by `chat` runs with
;; TROUPE_DELEGATION_DEPTH one higher, so the shell stops offering this
;; server to An agent that was itself called by An agent.

(require json
         racket/file
         racket/format
         racket/port
         racket/string
         (prefix-in keel: keel/operation)
         (prefix-in keel: keel/schema)
         (prefix-in keel: keel/value)
         (prefix-in keel: keel/error)
         mcp-stdio
         "../troupe/core/accounts.rkt"
         "../troupe/core/account-id.rkt"
         "../troupe/core/ops.rkt"
         (only-in "../troupe/core/history.rkt" current-history-dir history-append!)
         "../troupe/core/version.rkt"
         "../troupe/engines/acp.rkt")

(provide troupe-mcp-main
         troupe-tool-name)

;; Only a session the owner started gets the delegating tool (chat.send).
;; An agent that was itself called by An agent works alone: the nested
;; engine then starts without its own server, which keeps the inner
;; turn fast. The blocking chat stays with the CLI: an engine's tool
;; call has a timeout a full nested turn can exceed.
(define max-depth 1)

;; Tool names stay within [A-Za-z0-9_-]: agents.create becomes members_create.
(define (op-name operation)
  (keel:schema-command-name (keel:operation-command operation)))

;; Tool names are prefixed and stay within [A-Za-z0-9_]: agents.create
;; becomes troupe_agents_create, so an engine never confuses them with
;; its own tools or another server's.
(define (troupe-tool-name operation-name)
  (string-append "troupe_" (string-replace operation-name "." "_")))

;; JSON arrives with symbol keys; the table checks immutable hashes with
;; string keys at every level.
(define (canonical value)
  (cond
    [(hash? value)
     (make-immutable-hash
      (for/list ([(k v) (in-hash value)])
        (cons (if (symbol? k) (symbol->string k) k) (canonical v))))]
    [(list? value) (map canonical value)]
    [else value]))

(define (string-keys value)
  ;; App values back to jsexpr: keys become symbols, void becomes null.
  (cond
    [(void? value) (json-null)]
    [(hash? value) (for/hasheq ([(k v) (in-hash value)])
                     (values (string->symbol k) (string-keys v)))]
    [(list? value) (map string-keys value)]
    [else value]))

(define (type->json-schema type)
  (cond
    [(keel:optional-type? type)
     (hasheq 'anyOf (list (type->json-schema (keel:optional-type-element type))
                         (hasheq 'type "null")))]
    [(keel:list-type? type)
     (hasheq 'type "array" 'items (type->json-schema (keel:list-type-element type)))]
    [(keel:reference-type? type) (hasheq 'type "object")]
    [(keel:scalar-type? type)
     (hasheq 'type (case (keel:scalar-type-name type)
                     [(String Bytes) "string"]
                     [(Int64) "integer"]
                     [(Bool) "boolean"]
                     [(Float64) "number"]
                     [(Unit) "null"]
                     [else "object"]))]
    [else (hasheq 'type "object")]))

(define (operation->tool operation)
  (define command (keel:operation-command operation))
  (define parameters (keel:schema-command-parameters command))
  (tool (troupe-tool-name (op-name operation))
        (keel:operation-description operation)
        (hasheq 'type "object"
                'properties (for/hasheq ([p (in-list parameters)])
                              (values (string->symbol (keel:schema-parameter-name p))
                                      (type->json-schema (keel:schema-parameter-type p))))
                'required (for/list ([p (in-list parameters)]
                                     #:unless (keel:optional-type? (keel:schema-parameter-type p)))
                            (keel:schema-parameter-name p)))
        (lambda (args)
          (define result
            (keel:call-operation troupe-operations (op-name operation) (canonical args)))
          (if (keel:call-result-ok? result)
              (let ([v (keel:call-result-value result)])
                (when (string=? (op-name operation) "apps.call") (keep-card! v))
                (text-result (jsexpr->string (string-keys v))))
              (let ([e (keel:call-result-value result)])
                (text-result (jsexpr->string
                              (hasheq 'error (hasheq 'code (keel:app-error-code e)
                                                     'message (keel:app-error-message e)
                                                     'data (string-keys (keel:app-error-data e)))))
                             #:error? #t))))))

(define (delegation-depth)
  (define v (getenv "TROUPE_DELEGATION_DEPTH"))
  (define n (and v (string->number v)))
  (if (exact-nonnegative-integer? n) n 0))

;; A card an app answered a tool call with goes into the conversation
;; the agent is working in (the shell told this server which one), so
;; the page can show it where the conversation is. The agent reads
;; the text; the card is for the person.
(define (keep-card! v)
  (define card (and (hash? v) (hash-ref v "card" #f)))
  (define conversation (getenv "TROUPE_CONVERSATION"))
  (define dir (getenv "TROUPE_HISTORY_DIR"))
  (when (and (hash? card) (string? conversation) (string? dir))
    (with-handlers ([exn:fail? void])
      (parameterize ([current-history-dir dir])
        (history-append! conversation
                         (hash 'type "card" 'app (hash-ref v "app" "") 'tool (hash-ref v "tool" "")
                               'card card))))))

(define (troupe-tools)
  (define depth (delegation-depth))
  (for/list ([name (in-list (keel:operation-table-names troupe-operations))]
             #:unless (or (regexp-match? #rx"^delivery[.]" name)
                          (string=? name "chat")
                          (and (string=? name "chat.send") (>= depth max-depth))))
    (operation->tool (keel:lookup-operation troupe-operations name))))

;; Debug switch: while a file named troupe-mcp-debug sits in the system
;; temp directory, every line the engine sends is copied into it. The
;; engine starts this server and refuses an env entry, so a file is the
;; one switch the owner can set from the shell.
(define debug-flag (build-path (find-system-path 'pref-dir) "Troupe" "mcp-debug"))

;; Between the engine and mcp-stdio. The engine's client (rmcp 3.2)
;; speaks MCP 2026-07-28: no handshake, server/discover first, and a
;; server that names any other version is refused. mcp-stdio speaks
;; 2024-11-05 with a handshake. The gateway reconciles the two:
;;   - answers server/discover as a 2026-07-28 server (tools only);
;;   - performs mcp-stdio's handshake itself, unseen by the engine;
;;   - answers a legacy client's initialize and drops its initialized
;;     notice, so both kinds of client work;
;;   - everything else passes through untouched.
;; All writes to the engine go through one thread so lines never mix.
(define gateway-init-id "troupe-gateway-init")

;; The 2026-07-28 DiscoverResult. A client refuses the result without
;; the two caching fields, then falls back to the legacy handshake and
;; reports the mismatch as a protocol error.
(define (discover-reply id)
  (hasheq 'jsonrpc "2.0" 'id id
          'result (hasheq 'resultType "complete"
                          'supportedVersions (list "2026-07-28")
                          'capabilities (hasheq 'tools (hasheq))
                          '_meta (hasheq 'io.modelcontextprotocol/serverInfo
                                         (hasheq 'name "troupe" 'version app-version))
                          'ttlMs 0
                          'cacheScope "private")))

(define (init-reply id)
  (hasheq 'jsonrpc "2.0" 'id id
          'result (hasheq 'protocolVersion "2024-11-05"
                          'capabilities (hasheq 'tools (hasheq))
                          'serverInfo (hasheq 'name "troupe" 'version app-version))))

(define (parsed line)
  (with-handlers ([exn:fail? (lambda (_) #f)])
    (define v (with-input-from-string line read-json))
    (and (hash? v) v)))

(define (gateway in out)
  (define debug? (file-exists? debug-flag))
  (define-values (server-in server-in-write) (make-pipe))
  (define-values (engine-out engine-out-write) (make-pipe))
  ;; The handshake mcp-stdio needs, done before the engine says anything.
  (displayln (jsexpr->string
              (hasheq 'jsonrpc "2.0" 'id gateway-init-id 'method "initialize"
                      'params (hasheq 'protocolVersion "2024-11-05"
                                      'capabilities (hasheq)
                                      'clientInfo (hasheq 'name "troupe-gateway" 'version app-version))))
             server-in-write)
  (displayln (jsexpr->string (hasheq 'jsonrpc "2.0" 'method "notifications/initialized"))
             server-in-write)
  (flush-output server-in-write)
  ;; One writer to the engine; it ends when the engine's side is closed.
  (define writer
    (thread (lambda ()
              (let loop ()
                (define line (read-line engine-out 'any))
                (unless (eof-object? line)
                  (unless (and (parsed line)
                               (equal? (hash-ref (parsed line) 'id #f) gateway-init-id))
                    (displayln line out)
                    (flush-output out))
                  (loop))))))
  ;; The engine's lines: answer the two handshakes, forward the rest.
  (thread (lambda ()
            (let loop ()
              (define line (read-line in 'any))
              (cond
                [(eof-object? line) (close-output-port server-in-write)]
                [else
                 (when debug?
                   (with-output-to-file debug-flag (lambda () (displayln line)) #:exists 'append))
                 (define v (parsed line))
                 (define method (and v (hash-ref v 'method #f)))
                 (define id (and v (hash-ref v 'id 'null)))
                 (cond
                   [(equal? method "server/discover")
                    (displayln (jsexpr->string (discover-reply id)) engine-out-write)]
                   [(equal? method "initialize")
                    (displayln (jsexpr->string (init-reply id)) engine-out-write)]
                   [(equal? method "notifications/initialized") (void)]
                   [else (displayln line server-in-write)])
                 (flush-output server-in-write)
                 (flush-output engine-out-write)
                 (loop)]))))
  (values server-in
          engine-out-write
          ;; Called once serve has returned: the last replies are on
          ;; their way to the engine, so close the engine's side and
          ;; wait for the writer.
          (lambda ()
            (close-output-port engine-out-write)
            (thread-wait writer))))

(define (troupe-mcp-main #:in [in (current-input-port)]
                         #:out [out (current-output-port)]
                         #:log [log (current-error-port)])
  ;; The account is TROUPE_ACCOUNT, or the default account; every file the
  ;; tools touch is the account''s.
  (with-account (account-from-environment)
    (lambda ()
  ;; then inherit one level deeper. Doubao starts this server with an
  ;; empty environment, so the basics come back from the record first.
  (adopt-launch-environment!)
  (define tools (troupe-tools))
  (putenv "TROUPE_DELEGATION_DEPTH" (number->string (add1 (delegation-depth))))
  ;; With the debug flag present, what tools write to their log (an
  ;; engine's failure text included) goes to the flag file as well.
  (define debug-out
    (if (file-exists? debug-flag)
        (open-output-file debug-flag #:exists 'append)
        log))
  (define-values (server-in server-out finish) (gateway in out))
  (serve #:name "troupe"
         #:version app-version
         #:tools tools
         #:in server-in #:out server-out #:log debug-out)
  (finish))))

(module+ main
  (troupe-mcp-main))
