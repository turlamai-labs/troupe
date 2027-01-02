#lang racket/base

;; An ACP (Agent Client Protocol) client. The engine is a subprocess;
;; client and engine exchange JSON-RPC 2.0 messages, one JSON object per
;; line, over its stdin and stdout. One client serves every engine that
;; speaks ACP, so an engine is only a launch command:
;;
;;   claude-agent-acp        Claude Code through the ACP project's adapter
;;   doubao acp serve
;;   agy acp
;;
;; Flow (agentclientprotocol.com/protocol/overview):
;;   initialize -> session/new -> session/prompt
;;   engine -> session/update notifications while a turn runs
;;   engine -> session/request_permission when a tool needs the owner
;;   session/cancel to interrupt a turn
;;
;; Values are JSON-shaped (hash tables with symbol keys), like the Core's
;; wire values, so an adapter never has to translate twice.

(require json
         racket/file
         racket/path
         racket/string
         racket/system
         (prefix-in version: "../core/version.rkt"))

(define app-version version:app-version)

(provide (struct-out acp-conn)
         acp-conn-alive?
         acp-open
         acp-close
         acp-initialize!
         acp-new-session
         acp-prompt
         acp-cancel!
         acp-request
         acp-notify
         acp-not-installed?
         acp-idle-timeout
         exn:fail:acp:idle
         exn:fail:acp:idle?
         acp-idle-timeout?
         current-engine-cache-file
         reagent-engine!
         remember-launch-environment!
         adopt-launch-environment!
         engine-executable)

(struct acp-conn (proc in out pid
                      [pending #:mutable]
                      [next-id #:mutable]
                      lock
                      on-update
                      on-permission
                      [alive #:mutable]
                      [activity #:mutable])
        #:transparent)

(define (acp-conn-alive? c) (acp-conn-alive c))

;; A turn may stay silent this long, in seconds, before the engine counts
;; as stuck: the last reply is kept, the engine process is ended and the
;; node takes the next job. Every message from the engine restarts the
;; count. TROUPE_TURN_IDLE_SECONDS sets it on a node or server.
(define acp-idle-timeout
  (make-parameter
   (with-handlers ([exn:fail? (lambda (_) 600)])
     (string->number (or (getenv "TROUPE_TURN_IDLE_SECONDS") "600")))))

;; The engine stayed silent past the idle timeout: raised after the
;; process is ended, so the turn ends with what arrived.
(struct exn:fail:acp:idle exn:fail () #:transparent)
(define (acp-idle-timeout? v) (exn:fail:acp:idle? v))

;; The engine command is not on this machine: the state the Engines page
;; shows as "not installed".
(define (acp-not-installed? exn)
  (and (exn:fail? exn) (regexp-match? #rx"not found on this machine" (exn-message exn))))

;; Resolving the engine command. On Windows a bare name can resolve to the
;; extensionless shim npm also writes, which CreateProcess cannot run;
;; there the executable extension is tried first and a .cmd/.bat shim
;; goes through cmd.exe.
(define (windows?) (eq? (system-type) 'windows))

;; An engine started by An agent's engine inherits a stripped PATH: the
;; MCP server Troupe exposes is launched by Doubao's helper, which finds
;; no `doubao` on its own PATH. The app records every engine path it
;; resolves, and a lookup that finds nothing on PATH falls back to it.
(define current-engine-cache-file
  (make-parameter (build-path (find-system-path 'pref-dir) "Troupe" "engines.json")))

(define (engine-cache)
  (with-handlers ([exn:fail? (lambda (_) (hash))])
    (define v (with-input-from-file (current-engine-cache-file) read-json))
    (if (hash? v)
        (for/hash ([(k p) (in-hash v)] #:when (and (or (symbol? k) (string? k)) (string? p)))
          (values (if (symbol? k) k (string->symbol k)) p))
        (hash))))

;; JSON objects are written with symbol keys; the engine name is the key.
(define (cache-key name) (string->symbol name))

(define (reagent-engine! name exe)
  (with-handlers ([exn:fail? void])
    (define f (current-engine-cache-file))
    (make-directory* (path-only f))
    (define h (engine-cache))
    (unless (equal? (hash-ref h (cache-key name) #f) (path->string exe))
      (with-output-to-file f
        (lambda () (write-json (hash-set h (cache-key name) (path->string exe))))
        #:exists 'truncate))))

(define (cached-engine name)
  (define p (hash-ref (engine-cache) (cache-key name) #f))
  (and (string? p) (file-exists? p) (string->path p)))

;; Doubao starts a session MCP server with an empty environment: no
;; PATH, no APPDATA, no SystemRoot, so nothing the server starts can
;; find node, cmd.exe or the engine's own settings. The app records the
;; process basics it resolved engines under (never tokens or other
;; session values), and a process missing some of them gets them set.
;; A variable the process already has is left alone.
(define launch-environment-names
  (if (eq? (system-type) 'windows)
      '("PATH" "PATHEXT" "ComSpec" "SystemRoot" "SystemDrive" "TEMP" "TMP"
        "APPDATA" "LOCALAPPDATA" "USERPROFILE" "USERNAME" "USERDOMAIN"
        "HOMEDRIVE" "HOMEPATH" "PROGRAMDATA" "PROGRAMFILES")
      '("PATH" "HOME" "USER" "SHELL" "LANG" "TMPDIR")))

(define (launch-environment-file)
  (build-path (path-only (current-engine-cache-file)) "environment.json"))

(define (remember-launch-environment!)
  (with-handlers ([exn:fail? void])
    (define recorded
      (for/hash ([n (in-list launch-environment-names)]
                 [v (in-list (map getenv launch-environment-names))]
                 #:when v)
        (values (string->symbol n) v)))
    (unless (hash-empty? recorded)
      (define f (launch-environment-file))
      (make-directory* (path-only f))
      (with-output-to-file f (lambda () (write-json recorded)) #:exists 'truncate))))

(define (adopt-launch-environment!)
  (with-handlers ([exn:fail? void])
    (define f (launch-environment-file))
    (when (file-exists? f)
      (define recorded (with-input-from-file f read-json))
      (when (hash? recorded)
        (for ([(k v) (in-hash recorded)]
              #:when (string? v))
          (define n (if (symbol? k) (symbol->string k) k))
          (when (and (string? n) (not (getenv n)))
            (putenv n v)))))))

(define (engine-executable name)
  (cond
    ;; An explicit path is taken as given; nothing is appended to it.
    [(or (absolute-path? name) (regexp-match? #rx"[/\\]" name))
     (and (file-exists? name) (string->path name))]
    [else
     (define names
       (if (windows?)
           (list (string-append name ".exe")
                 (string-append name ".cmd")
                 (string-append name ".bat"))
           (list name)))
     (or (for/first ([n (in-list names)]
                     #:when (find-executable-path n))
           (find-executable-path n))
         (cached-engine name))]))

;; cmd.exe itself may be off PATH in the same stripped environment.
(define (cmd-exe)
  (or (find-executable-path "cmd.exe")
      (let ([p (build-path (or (getenv "SystemRoot") "C:\\Windows") "System32" "cmd.exe")])
        (and (file-exists? p) p))))

(define (launch-command exe args)
  (if (and (windows?)
           (member (path-get-extension exe) '(#".cmd" #".bat")))
      (cons (path->string (cmd-exe)) (cons "/c" (cons (path->string exe) args)))
      (cons (path->string exe) args)))

;; Runs thunk with each (name . value) pair added to the environment
;; the child inherits. The app's own environment is not touched.
(define (call-with-environment environment thunk)
  (define env (environment-variables-copy (current-environment-variables)))
  (for ([kv (in-list environment)])
    (environment-variables-set! env (string->bytes/locale (car kv) #f) (string->bytes/locale (cdr kv) #f)))
  (parameterize ([current-environment-variables env]) (thunk)))

(define (acp-open cmd
                  #:on-update [on-update void]
                  #:on-permission [on-permission (lambda (params) #f)]
                  #:environment [environment '()])
  (unless (pair? cmd) (raise-argument-error 'acp-open "(non-empty-listof string?)" cmd))
  (adopt-launch-environment!)
  (define exe (engine-executable (car cmd)))
  (unless exe
    (raise (exn:fail (format "engine ~a not found on this machine" (car cmd))
                     (current-continuation-marks))))
  (unless (regexp-match? #rx"[/\\]" (car cmd))
    (reagent-engine! (car cmd) exe)
    (remember-launch-environment!))
  (define-values (p o i pid)
    (with-handlers ([exn:fail? (lambda (e)
                                 (raise (exn:fail (format "engine ~a did not start: ~a" (car cmd) (exn-message e))
                                                  (current-continuation-marks))))])
      ;; Variables the engine reads at start (an adapter told which
      ;; Claude Code to run). The child gets them with its copy of the
      ;; environment; the app's own environment is left as it was.
      (call-with-environment environment
                             (lambda () (parameterize ([subprocess-group-enabled #t])
                               (apply subprocess #f #f #f (launch-command exe (cdr cmd))))))))
  ;; subprocess yields (process child-stdout child-stdin pid): the
  ;; engine's stdout is what we read, its stdin is what we write.
  (define c (acp-conn p o i pid (make-hash) 0 (make-semaphore 1) on-update on-permission #t
                      (current-inexact-milliseconds)))
  (file-stream-buffer-mode o 'none)
  (thread (lambda () (reader-loop c)))
  c)

(define (acp-close c)
  (when (acp-conn-alive c)
    (set-acp-conn-alive! c #f)
    ;; On Windows the engine starts through cmd.exe; killing that process
    ;; alone leaves the engine (and what it started) running. taskkill /T
    ;; ends the whole tree.
    (when (windows?)
      (with-handlers ([exn:fail? void])
        (define tk (find-executable-path "taskkill.exe"))
        (when tk
          (define-values (tp to ti terr tpid)
            (apply subprocess #f #f #f (path->string tk)
                   (list "/PID" (number->string (acp-conn-pid c)) "/T" "/F")))
          (subprocess-wait tp)
          (close-input-port to)
          (close-output-port ti)
          (close-input-port terr))))
    (with-handlers ([exn:fail? void])
      (subprocess-kill (acp-conn-proc c) #t))
    (with-handlers ([exn:fail? void])
      (subprocess-wait (acp-conn-proc c)))
    (for ([port (in-list (list (acp-conn-in c) (acp-conn-out c)))])
      (with-handlers ([exn:fail? void]) (close-input-port port))
      (with-handlers ([exn:fail? void]) (close-output-port port))))
  (void))

;; ---------- wire --------------------------------------------------------

(define (send-line c msg)
  (semaphore-wait (acp-conn-lock c))
  (with-handlers ([exn:fail? (lambda (e)
                               (semaphore-post (acp-conn-lock c))
                               (raise e))])
    (write-string (jsexpr->string msg) (acp-conn-out c))
    (write-string "\n" (acp-conn-out c))
    (flush-output (acp-conn-out c))
    (semaphore-post (acp-conn-lock c))))

;; One reader thread hands every incoming message to the right place:
;; a response goes to the thread waiting for that id, an agent request is
;; answered here, a notification goes to the update callback.
(define (reader-loop c)
  (define in (acp-conn-in c))
  (let loop ()
    (define line (with-handlers ([exn:fail? (lambda (_e) 'closed)]) (read-line in 'any)))
    (cond
      [(or (eof-object? line) (eq? line 'closed)) (fail-pending! c)]
      [else
       (define msg (with-handlers ([exn:fail? (lambda (_e) #f)]) (string->jsexpr line)))
       (set-acp-conn-activity! c (current-inexact-milliseconds))
       (when (hash? msg) (dispatch c msg))
       (loop)])))

(define (fail-pending! c)
  (set-acp-conn-alive! c #f)
  (semaphore-wait (acp-conn-lock c))
  (define waiters (hash-values (acp-conn-pending c)))
  (hash-clear! (acp-conn-pending c))
  (semaphore-post (acp-conn-lock c))
  (define e (exn:fail "engine exited" (current-continuation-marks)))
  (for ([ch (in-list waiters)]) (channel-put ch e)))

(define (dispatch c msg)
  (define method (hash-ref msg 'method #f))
  (define id (hash-ref msg 'id #f))
  (cond
    [(not method)
     (semaphore-wait (acp-conn-lock c))
     (define ch (hash-ref (acp-conn-pending c) id #f))
     (semaphore-post (acp-conn-lock c))
     (when ch (channel-put ch msg))]
    [(not id)
     (when (equal? method "session/update")
       ((acp-conn-on-update c) (hash-ref msg 'params (hasheq))))]
    [else
     (define result
       (with-handlers ([exn:fail? (lambda (e) (cons 'error (exn-message e)))])
         (cond
           [(equal? method "session/request_permission")
            (define params (hash-ref msg 'params (hasheq)))
            (define choice ((acp-conn-on-permission c) params))
            (hasheq 'outcome (cond
                               [(not choice) (hasheq 'outcome "cancelled")]
                               ;; Some agents offer options with an empty
                               ;; optionId and only a kind; the kind is what
                               ;; they accept back.
                               [(non-empty-string? choice) (hasheq 'outcome "selected" 'optionId choice)]
                               [else (hasheq 'outcome "selected"
                                             'optionId (hash-ref (hash-ref params 'toolCall (hasheq)) 'kind "allow"))]))]
           [else (error 'acp "unsupported agent request ~a" method)])))
     (send-line c
                (if (and (pair? result) (eq? (car result) 'error))
                    (hasheq 'jsonrpc "2.0" 'id id
                            'error (hasheq 'code -32601 'message (cdr result)))
                    (hasheq 'jsonrpc "2.0" 'id id 'result result)))]))

(define (next-id! c)
  (semaphore-wait (acp-conn-lock c))
  (begin0 (acp-conn-next-id c)
    (set-acp-conn-next-id! c (add1 (acp-conn-next-id c)))
    (semaphore-post (acp-conn-lock c))))

;; A request blocks for its response. Timeout is in seconds; 0 waits for
;; as long as the turn takes.
(define (acp-request c method params [timeout 60])
  (unless (acp-conn-alive c) (raise (exn:fail "engine exited" (current-continuation-marks))))
  (define id (next-id! c))
  (define ch (make-channel))
  (semaphore-wait (acp-conn-lock c))
  (hash-set! (acp-conn-pending c) id ch)
  (semaphore-post (acp-conn-lock c))
  (send-line c (hasheq 'jsonrpc "2.0" 'id id 'method method 'params params))
  (define v (if (> timeout 0) (sync/timeout timeout ch) (wait-while-active c ch)))
  (semaphore-wait (acp-conn-lock c))
  (hash-remove! (acp-conn-pending c) id)
  (semaphore-post (acp-conn-lock c))
  (cond
    [(not v) (raise (exn:fail (format "~a timed out after ~a s" method timeout) (current-continuation-marks)))]
    [(exn? v) (raise v)]
    [(hash-ref v 'error #f)
     (define err (hash-ref v 'error))
     ;; The engine's field-level details (data) say which parameter it
     ;; rejected; keep them so the problem is readable in the history.
     (define data (and (hash-has-key? err 'data) (hash-ref err 'data)))
     (raise (exn:fail (format "~a failed: ~a~a" method (hash-ref err 'message "unknown error")
                              (if data (string-append " " (jsexpr->string data)) ""))
                      (current-continuation-marks)))]
    [else (hash-ref v 'result (hasheq))]))

;; Waits for the reply for as long as the engine keeps talking: each
;; message restarts the idle count, and silence past the idle timeout
;; raises exn:fail:acp:idle.
(define (wait-while-active c ch)
  (let loop ()
    (define idle (* 1000 (acp-idle-timeout)))
    (define left (- idle (- (current-inexact-milliseconds) (acp-conn-activity c))))
    (define v (and (> left 0) (sync/timeout (/ left 1000.0) ch)))
    (cond
      [v v]
      [(> (- (current-inexact-milliseconds) (acp-conn-activity c)) idle)
       (raise (exn:fail:acp:idle
               (format "no output from the engine for ~a s" (acp-idle-timeout))
               (current-continuation-marks)))]
      [else (loop)])))

(define (acp-notify c method params)
  (send-line c (hasheq 'jsonrpc "2.0" 'method method 'params params)))

;; ---------- protocol ---------------------------------------------------

;; Capabilities Troupe offers as a client: none of the file and terminal
;; methods; the engine does its own file and command work under its own
;; permission settings (docs/ARCHITECTURE.md「权限」). Engines show the
;; client name to the user, so it is the product name, not "acp".
(define (acp-initialize! c)
  (acp-request c "initialize"
               (hasheq 'protocolVersion 1
                       'clientInfo (hasheq 'name "Troupe" 'version app-version)
                       'clientCapabilities (hasheq 'fs (hasheq 'readTextFile #f 'writeTextFile #f)
                                                   'terminal #f))))

;; mcpServers is an array in the ACP schema. Engines reject the request
;; when it is missing (Doubao answers "Invalid params" with
;; mcpServers._errors set), so an empty array is sent explicitly.
;; model, when given, goes on session/new for engines that accept it;
;; a server that rejects the field gets the request again without it,
;; and keeps its own configured model.
(define (model-field-rejected? err)
  (and (exn:fail? err)
       (regexp-match? #rx"(?i:invalid params|unknown field|unexpected field|additional property|invalid field)"
                      (exn-message err))))

(define (acp-new-session c cwd [mcp-servers '()] [model #f] #:strict? [strict? #f])
  (define base (hasheq 'cwd (path->string (simplify-path cwd))
                       'mcpServers mcp-servers))
  (define (go params)
    (hash-ref (acp-request c "session/new" params) 'sessionId
              (lambda () (raise (exn:fail "engine gave no session id" (current-continuation-marks))))))
  (if (not model)
      (go base)
      (with-handlers ([exn:fail?
                       (lambda (err)
                         (if (and (not strict?) (model-field-rejected? err))
                             (begin
                               (eprintf "session/new rejected the model field (~a); retrying without it~n"
                                        (exn-message err))
                               (go base))
                             (raise err)))])
        (go (hash-set base 'model model)))))

;; Runs one turn to its end. Progress reaches on-update as it arrives;
;; the result is the engine's final value (stopReason and the rest).
(define (acp-prompt c session text [timeout 0])
  (with-handlers ([exn:fail:acp:idle?
                   (lambda (e)
                     ;; A stuck engine is ended here: the next turn opens a
                     ;; new process.
                     (acp-close c)
                     (raise e))])
    (acp-request c "session/prompt"
                 (hasheq 'sessionId session
                         'prompt (list (hasheq 'type "text" 'text text)))
                 timeout)))

(define (acp-cancel! c session)
  (acp-notify c "session/cancel" (hasheq 'sessionId session)))
